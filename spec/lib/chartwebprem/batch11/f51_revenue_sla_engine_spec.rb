require 'rails_helper'

RSpec.describe 'R21-F51 ticket operation', type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:ticket) { create(:conversation, account: account) }
  let(:headers) { admin.create_new_auth_token.merge('Idempotency-Key' => 'receipt.1') }
  let(:setting) do
    Chartwebprem::StateRecord.create!(tenant_id: account.id, feature_id: 'R21-F51', entity_key: 'default', created_by: admin.id, payload: policy)
  end
  let(:input) { { conversation_id: ticket.display_id, expected_version: setting.version } }
  let(:records) { Chartwebprem::OperationReceipt.where(account: account, feature_id: 'R21-F51') }
  let(:company) { create(:company, :without_domain, account: account) }
  let(:policy) { { companies: { company.id.to_s => 'crm-17' } } }
  let(:snapshot) do
    Chartwebprem::RevenueSlaPolicy.create!(tenant_id: account.id, account_external_id: 'crm-17', arr_tier: 'enterprise',
                                           days_to_renewal: 60, target_response_minutes: 15)
  end

  before do
    ticket.contact.update!(company: company)
    snapshot
  end

  around { |example| with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32)) { example.run } }

  def submit(body = input, auth = headers, slug = 'revenue-sla-engine')
    post "/api/v2/chartwebprem/#{slug}/#{setting.id}/operations?account_id=#{account.id}", params: body, headers: auth, as: :json
  end

  it 'scopes the operation to the current administrator and rejects a foreign setting' do
    submit(input, {})
    expect(response).to have_http_status(:unauthorized)
    agent = create(:user, account: account, role: :agent)
    submit(input, agent.create_new_auth_token.merge('x-actor-roles' => 'administrator'))
    expect(response).to have_http_status(:forbidden)
    other = create(:account)
    setting.update!(tenant_id: other.id)
    submit
    expect(response).to have_http_status(:not_found)
    expect(records).to be_empty
  end

  it 'rejects malformed data, missing keys and stale or disabled settings before acting' do
    submit(input.merge(conversation_id: '2'))
    expect(response).to have_http_status(:bad_request)
    submit(input.merge(tenant_id: 1))
    expect(response).to have_http_status(:bad_request)
    submit(input, headers.except('Idempotency-Key'))
    expect(response).to have_http_status(:bad_request)
    submit(input.merge(expected_version: 99))
    expect(response).to have_http_status(:conflict)
    setting.update!(status: 'degraded')
    submit
    expect(response).to have_http_status(:conflict)
    expect(records).to be_empty
  end

  it 'commits a single receipt, replays it under the other slug and rejects key reuse' do
    submit
    expect(response).to have_http_status(:created)
    expect(response.headers['Cache-Control']).to include('no-store')
    receipt = response.parsed_body
    expect(receipt['result']).to be_present
    submit(input, headers, 'r26-revenue-tier-renewal-aware-sla-engine')
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq(receipt)
    another = create(:conversation, account: account)
    submit(input.merge(conversation_id: another.display_id))
    expect(response).to have_http_status(:conflict)
    expect(records.count).to eq(1)
  end

  it 'does not create receipts for malformed or injected policy fields' do
    setting.update!(payload: { invalid: true })
    submit
    expect(response).to have_http_status(:bad_request)
    expect(records).to be_empty
  end

  it 'applies the inclusive renewal cutoff and leaves the CRM snapshot unchanged' do
    submit
    expect(response.parsed_body['result']).to include('tier' => 'enterprise', 'target_minutes' => 7, 'renewal_boost' => true)
    expect(snapshot.reload.target_response_minutes).to eq(15)
    snapshot.update!(days_to_renewal: 61)
    submit(input, headers.merge('Idempotency-Key' => 'new-tier'))
    expect(response.parsed_body['result']['target_minutes']).to eq(15)
  end

  it 'refuses expired data even when another tenant has a fresh row for the same identifier' do
    snapshot.update!(updated_at: 301.seconds.ago)
    snapshot.dup.tap { |row| row.update!(tenant_id: create(:account).id, updated_at: Time.current) }
    submit
    expect(response).to have_http_status(:conflict)
    expect(records).to be_empty
  end

  it 'cannot use a company mapping for a different company' do
    ticket.contact.update!(company: nil)
    submit
    expect(response).to have_http_status(:not_found)
  end

  context 'with an upstream snapshot publisher' do
    let(:endpoint) { "/api/v2/chartwebprem/revenue-sla-engine/#{setting.id}/snapshots?account_id=#{account.id}" }
    let(:credentials) { { 'Authorization' => "Bearer #{admin.access_token.token}" } }
    let(:source) do
      { account_external_id: 'crm-17', company_id: company.id, arr_tier: 'pro', days_to_renewal: 100, expected_version: 1,
        observed_at: Time.current.utc.iso8601(6) }
    end

    before do
      account.enable_features!('api_and_webhooks')
      snapshot.update!(updated_at: 1.minute.ago)
    end

    def publish(payload = source, auth = credentials)
      with_modified_env('CHARTWEBPREM_R26_PUBLISHER_ID' => admin.id.to_s) do
        post endpoint, params: payload, headers: auth, as: :json
      end
    end

    it 'refuses sessions and accounts outside the explicit upstream binding' do
      publish(source, headers)
      expect(response).to have_http_status(:forbidden)
      publish(source.merge(account_external_id: 'another'))
      expect(response).to have_http_status(:not_found)
      publish(source.merge(observed_at: 6.minutes.ago.utc.iso8601(6)))
      expect(response).to have_http_status(:bad_request)
      publish(source.merge(arr_tier: 'unknown'))
      expect(response).to have_http_status(:bad_request)
      post endpoint, params: source, headers: credentials, as: :json
      expect(response).to have_http_status(:forbidden)
    end

    it 'rejects malformed bindings without recording an observation' do
      setting.update!(payload: { companies: [company.id] })
      expect { publish }.not_to change(Chartwebprem::RevenueSlaPolicy, :count)
      expect(response).to have_http_status(:bad_request)
    end

    it 'replays one observation and prevents stale, conflicting or forged replacements' do
      publish
      expect(response).to have_http_status(:created)
      publish
      expect(response).to have_http_status(:ok)
      publish(source.merge(arr_tier: 'enterprise'))
      expect(response).to have_http_status(:conflict)
      publish(source.merge(observed_at: 5.seconds.ago.utc.iso8601(6)))
      expect(response).to have_http_status(:conflict)
      publish(source.merge(expected_version: 2))
      expect(response).to have_http_status(:conflict)
    end

    it 'revises the active timer once and ignores stale or cross-account workers' do
      submit
      record = records.sole
      prior = record.result.fetch('deadline')
      publish
      id = response.parsed_body.fetch('id')
      job = Chartwebprem::RefreshRevenueTimersJob
      job.perform_now(create(:account).id, id)
      expect(record.reload.result['deadline']).to eq(prior)
      2.times { job.perform_now(account.id, id) }
      expect(record.reload.result).to include('previous_deadline' => prior, 'target_minutes' => 60, 'tier' => 'pro')
      expect(Chartwebprem::OutboxEvent.where(tenant_id: account.id, feature_id: 'R21-F51').count).to eq(2)
      key = "cwp:revenue:#{account.id}:#{id}:#{source[:observed_at]}"
      expect(Redis::Alfred.with { |conn| conn.ttl(key) }).to be_between(1, 300)
      travel_to(301.seconds.from_now) do
        submit(input, headers.merge('Idempotency-Key' => 'after-ttl'))
        expect(response).to have_http_status(:conflict)
      end
    end
  end
end
