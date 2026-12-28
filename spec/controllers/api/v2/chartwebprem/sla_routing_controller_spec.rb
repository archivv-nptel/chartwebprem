require 'rails_helper'

RSpec.describe 'SLA Routing operations', type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:headers) { admin.create_new_auth_token.merge('Idempotency-Key' => 'create-001') }
  let(:valid) { { name: 'Priority', priority: 'high', first_response_minutes: 15, resolution_minutes: 60 }.merge(schema_version: 1) }
  let(:changed) { { name: 'Updated' } }

  around { |example| with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32)) { example.run } }

  def endpoint(path = '', slug = 'sla-routing', tenant = account)
    "/api/v2/chartwebprem/#{slug}/policies#{path}?account_id=#{tenant.id}"
  end

  def submit
    post endpoint, params: valid, headers: headers, as: :json
    expect(response).to have_http_status(:created)
    expect(response.headers['Cache-Control']).to include('no-store')
    response.parsed_body.fetch('id')
  end

  it 'persists exactly one operation across retries on both routes and refuses changed input' do
    id = submit
    post endpoint('', 'sla-timers-escalation-routing'), params: valid, headers: headers, as: :json
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include('id' => id, 'replayed' => true)
    post endpoint, params: valid.merge(changed), headers: headers, as: :json
    expect(response).to have_http_status(:conflict)
    get endpoint, headers: headers
    expect(response.parsed_body.fetch('policies').pluck('id')).to eq([id])
  end

  it 'checks optimistic versions on update and deletion and preserves the tombstone' do
    path = "/#{submit}"
    patch endpoint(path), params: changed.merge(schema_version: 1, expected_version: 1), headers: headers, as: :json
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body['version']).to eq(2)
    patch endpoint(path), params: changed.merge(schema_version: 1, expected_version: 1), headers: headers, as: :json
    expect(response).to have_http_status(:conflict)
    delete endpoint(path), params: { schema_version: 1, expected_version: 1 }, headers: headers, as: :json
    expect(response).to have_http_status(:conflict)
    delete endpoint(path), params: { schema_version: 1, expected_version: 2 }, headers: headers, as: :json
    expect(response).to have_http_status(:no_content)
    post endpoint, params: valid, headers: headers, as: :json
    expect(response).to have_http_status(:conflict)
  end

  it 'rejects invalid schemas, untrusted attributes, missing keys and spoofed identity' do
    [valid.merge(schema_version: 2), valid.merge(actor_id: 3), { schema_version: 1 }].each do |invalid|
      post endpoint, params: invalid, headers: headers, as: :json
      expect(response).to have_http_status(:bad_request)
    end
    post endpoint, params: valid, headers: headers.except('Idempotency-Key'), as: :json
    expect(response).to have_http_status(:bad_request)
    get endpoint, headers: headers.merge('X-Tenant-Id' => '999999')
    expect(response).to have_http_status(:forbidden)
    agent = create(:user, account: account, role: :agent)
    get endpoint, headers: agent.create_new_auth_token
    expect(response).to have_http_status(:forbidden)
  end

  it 'isolates records and resumes the audit event stream without private inputs' do
    id = submit
    other = create(:account)
    user = create(:user, account: other, role: :administrator)
    get endpoint("/#{id}", 'sla-routing', other), headers: user.create_new_auth_token
    expect(response).to have_http_status(:not_found)
    get endpoint('/stream'), headers: headers
    expect(response.media_type).to eq('text/event-stream')
    expect(response.body).to include(id, 'operation.progress', 'checksum')
    expect(response.body).not_to include('welcome', 'Reset password', 'Priority')
    get endpoint('/stream'), headers: headers.merge('Last-Event-ID' => '1')
    expect(response.body).not_to include(id)
  end

  describe 'escalation decisions' do
    let(:source) { 'Unexpected production outage with confidential details' }
    let(:policy) { submit }
    let(:input) do
      { schema_version: 1, policy_id: policy, created_at: '2026-12-28T09:00:00Z', source_text: source,
        evaluated_at: '2026-12-28T09:30:00Z', first_responded_at: '2026-12-28T09:29:00Z' }
    end
    let(:hook) { create(:webhook, account: account, subscriptions: ['sla_escalation_evaluated']) }

    def evaluate(payload = input)
      post endpoint('/evaluate'), params: payload, headers: headers.merge('Idempotency-Key' => 'decision-1'), as: :json
    end

    it 'preserves a late response breach, replays without re-evaluating and excludes customer data from the delivery' do
      hook
      with_modified_env('CHARTWEBPREM_R38_SLA_URL' => nil) { evaluate }
      expect(response).to have_http_status(:created)
      original = response.parsed_body
      expect(original['payload']).to include('breach_state' => 'breached', 'fallback_used' => true, 'escalation_tier' => 'EXECUTIVE')
      evaluate
      expect(response.parsed_body).to include('id' => original['id'], 'replayed' => true)
      evaluate(input.merge(source_text: 'Changed'))
      expect(response).to have_http_status(:conflict)
      expect(Chartwebprem::OutboxEvent.count).to eq(1)
      expect(Chartwebprem::OutboxEvent.first.payload.to_json).not_to include('confidential')
    end

    it 'retries a transient delivery with one signed delivery ID and stops on success' do
      hook
      evaluate
      event = Chartwebprem::OutboxEvent.first
      attempts = []
      allow(SafeFetch).to receive(:fetch) do |url, body:, headers:, **|
        stamp = headers.fetch('X-Chatwoot-Timestamp')
        signature = OpenSSL::HMAC.hexdigest('SHA256', hook.secret, "#{stamp}.#{body}")
        attempts << [url, headers.fetch('X-Chatwoot-Delivery'), headers.fetch('X-Chatwoot-Signature') == "sha256=#{signature}"]
        raise SafeFetch::HttpError, '503' if attempts.one?
      end
      3.times { Chartwebprem::SlaCallbackJob.perform_now }
      expect(event.reload).to have_attributes(attempts: 2, status: 'delivered')
      expect(attempts).to eq([[hook.url, event.id, true]] * 2)
    end

    it 'marks revoked subscriptions cancelled before network dispatch' do
      hook
      evaluate
      hook.update!(subscriptions: ['message_created'])
      Chartwebprem::SlaCallbackJob.perform_now
      expect(Chartwebprem::OutboxEvent.first.status).to eq('cancelled')
    end

    it 'does not fan out to another account or accept reversed timestamps' do
      create(:webhook, subscriptions: ['sla_escalation_evaluated'])
      evaluate(input.merge(evaluated_at: '2026-12-27T23:00:00Z'))
      expect(response).to have_http_status(:bad_request)
      evaluate
      expect(response).to have_http_status(:created)
      expect(Chartwebprem::OutboxEvent.count).to eq(0)
    end
  end

  describe 'ticket deadlines' do
    let(:ticket) { create(:conversation, account: account).reload }
    let(:policy) { submit }

    def schedule
      attrs = { schema_version: 1, conversation_id: ticket.display_id, expected_version: 1 }
      post endpoint("/#{policy}/watch"), params: attrs, headers: headers.merge('Idempotency-Key' => 'watch-one'), as: :json
    end

    it 'deduplicates watches, ignores early jobs and issues just one alert across redelivery' do
      schedule
      expect(response).to have_http_status(:created)
      schedule
      expect(response).to have_http_status(:ok)
      expect(Chartwebprem::SlaWatch.pending.count).to eq(2)
      event = Chartwebprem::SlaWatch.pending.find_by("payload->>'window' = 'first_response_minutes'")
      Chartwebprem::SlaDeadlineJob.perform_now(event.id)
      expect(event.reload.status).to eq('scheduled')
      travel 16.minutes do
        2.times { Chartwebprem::SlaDeadlineJob.perform_now(event.id) }
      end
      expect(event.reload.status).to eq('fired')
      expect(Chartwebprem::StateRecord.where("payload->>'record_type' = 'sla_evaluation'").count).to eq(1)
    end

    it 'cancels satisfied first response timers and superseded policy versions' do
      schedule
      ticket.update!(first_reply_created_at: Time.current)
      travel 16.minutes do
        Chartwebprem::SlaWatch.pending.ids.each { |id| Chartwebprem::SlaDeadlineJob.perform_now(id) }
      end
      expect(Chartwebprem::SlaWatch.pending.count).to eq(1)
      patch endpoint("/#{policy}"), params: changed.merge(schema_version: 1, expected_version: 1), headers: headers, as: :json
      travel 65.minutes do
        Chartwebprem::SlaWatch.pending.ids.each { |id| Chartwebprem::SlaDeadlineJob.perform_now(id) }
      end
      expect(Chartwebprem::OutboxEvent.where(status: 'cancelled').count).to eq(2)
    end
  end
end
