require 'rails_helper'

RSpec.describe 'R07 telemetry and usage', type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:capture) { Chartwebprem::TelemetryCapture.new(account.id) }
  let(:events) { Chartwebprem::TelemetryCapture.events.where(tenant_id: account.id) }
  let(:job) { Chartwebprem::TelemetryExportJob }
  let(:exporter) { instance_double(Chartwebprem::TelemetryExporter) }
  let(:window) { { schema_version: 1, service_name: 'inbox', head_sample_rate: 0, traces: [trace] } }
  let(:trace) { { trace_id: 'a1', status: 'error', latency_ms: 41, cost_usd: 0 } }

  around do |example|
    with_modified_env('CHARTWEBPREM_R07_ACCOUNTS' => account.id.to_s, 'CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32)) { example.run }
  end

  def submit(body = window)
    url = "/api/v2/chartwebprem/r07-telemetry-error-usage-metering-hook/windows?account_id=#{account.id}"
    post url, params: body, headers: admin.create_new_auth_token.merge('Idempotency-Key' => 'window'), as: :json
  end

  def meter
    Chartwebprem::UsageLedger.create!(tenant_id: account.id, actor_id: admin.id, feature_id: 'R21-F02', operation: 'create', units: 1)
  end

  it 'validates untrusted windows and never turns client samples into exportable spans' do
    submit(window.merge(traces: [trace.merge(text: 'sensitive')]))
    expect(response).to have_http_status(:bad_request)
    submit(window.merge(head_sample_rate: '0'))
    expect(response).to have_http_status(:bad_request)
    submit
    expect(response).to have_http_status(:created)
    expect(response.parsed_body.dig('payload', 'slo_alert')).to be(true)
    submit
    expect(response).to have_http_status(:ok)
    expect(events.sole.payload['kind']).to eq('usage')
    expect(events.sole.payload.to_json).not_to match(/sensitive|a1|actor_id/)
  end

  it 'keeps usage and its outbox entry in the same transaction' do
    Chartwebprem::UsageLedger.transaction do
      row = meter
      expect(events.sole.id).to eq(row.id)
      raise ActiveRecord::Rollback
    end
    expect(events.count).to eq(0)
    expect(Chartwebprem::UsageLedger.count).to eq(0)
  end

  it 'retains errors, slow traces and cost anomalies when the bounded queue overflows' do
    stub_const('Chartwebprem::TelemetryCapture::CAPACITY', 2)
    capture.observe(status: 'error', latency_ms: 1)
    capture.observe(status: 'ok', latency_ms: 500)
    capture.observe(status: 'ok', latency_ms: 1, cost_usd: 0.05)
    expect(capture.stats).to include(queued: 2, overflow: 1)
    expect(capture.flush).to eq(2)
    expect(capture.flush).to eq(0)
    expect(events.map { |row| row.payload['reason'] }).to contain_exactly('tail_error', 'tail_high_latency', 'tail_cost_anomaly')
    expect { capture.observe(status: 'secret', latency_ms: -1) }.to raise_error(ArgumentError)
  end

  it 'retries failed metering without duplicating delivery IDs or exporting tenant data' do
    ledger = meter
    allow(Chartwebprem::TelemetryExporter).to receive(:new).and_return(exporter)
    allow(exporter).to receive(:call).and_raise(Chartwebprem::TelemetryExporter::Unavailable)
    job.perform_now(account.id)
    expect(events.sole.status).to eq('pending')
    allow(exporter).to receive(:call).and_return(true)
    travel_to(2.minutes.from_now) { job.perform_now(account.id) }
    job.perform_now(account.id)
    expect(events.sole.status).to eq('delivered')
    expect(events.sole.attempts).to eq(2)
    expect(exporter).to have_received(:call).with(account.id, [events.sole]).twice
    expect(events.sole.id).to eq(ledger.id)
    expect { Chartwebprem::TelemetryExporter.allocate.batch(account.id + 1, events.to_a) }.to raise_error(ArgumentError)
  end

  it 'retries only failed events belonging to the authenticated account' do
    row = meter
    events.find(row.id).update!(status: 'failed', attempts: 8)
    other = create(:account)
    foreign = Chartwebprem::TelemetryCapture.events.create!(tenant_id: other.id, payload: {}, payload_sha256: 'x', status: 'failed', attempts: 8)
    path = "/api/v2/chartwebprem/telemetry-slo/windows/retry?account_id=#{account.id}"
    post path, params: { schema_version: 1 }, headers: admin.create_new_auth_token, as: :json
    expect(response).to have_http_status(:accepted)
    expect(response.parsed_body).to include('requeued' => 1)
    expect(events.find(row.id).attempts).to eq(0)
    expect(foreign.reload.status).to eq('failed')
  end

  it 'records the authenticated request without copying route inputs or creating an invoice' do
    expect(Chartwebprem::TelemetryCapture).to receive(:new).with(account.id).and_return(capture)
    expect(capture).to receive(:observe).with(status: 'ok', latency_ms: a_value >= 0).and_call_original
    get "/api/v1/accounts/#{account.id}/agent_bots", params: { query: 'sensitive' }, headers: admin.create_new_auth_token
    expect(response).to have_http_status(:ok)
    capture.flush
    expect(events.pluck(:payload).to_json).not_to include('sensitive')
    expect(Chartwebprem::UsageLedger.count).to eq(0)
  end

  it 'reclaims abandoned leases, quarantines invalid payloads and checks membership' do
    meter
    events.sole.update!(payload: { 'actor' => 'secret' }, status: 'sending', updated_at: 2.minutes.ago)
    job.perform_now(account.id)
    expect(events.sole.status).to eq('corrupt')
    get "/api/v2/chartwebprem/telemetry-slo/windows?account_id=#{create(:account).id}", headers: admin.create_new_auth_token
    expect(response.status).to be_in([401, 403, 404])
  end
end
