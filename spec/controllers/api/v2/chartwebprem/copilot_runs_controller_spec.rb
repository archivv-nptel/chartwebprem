require 'rails_helper'

RSpec.describe 'Copilot sidecar API', type: :request do
  around { |example| with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(40)) { example.run } }

  let(:account) { create(:account) }
  let(:user) { create(:user, account: account, role: :administrator) }
  let(:conversation) { create(:conversation, account: account) }
  let(:path) { '/api/v2/chartwebprem/ts-ai-agent-co-pilot-sidecar/runs' }
  let(:endpoint) { "#{path}?account_id=#{account.id}" }
  let(:headers) { user.create_new_auth_token.merge('Idempotency-Key' => 'client-1') }
  let(:payload) do
    { version: 'internal.core.v1', conversation_id: conversation.display_id, tasks: { reply_suggestion: ['summarize'], summarize: [] } }
  end

  before { account.enable_features!('captain_tasks', 'api_and_webhooks') }

  describe 'submitting a plan' do
    it 'enqueues one job and returns a versioned snapshot and a link to its progress' do
      expect do
        post endpoint, headers: headers, params: payload, as: :json
      end.to have_enqueued_job(CopilotSidecarJob).with(account.id, kind_of(Integer)).once
      expect(response).to have_http_status(:accepted)
      first = response.parsed_body
      expect(first).to include('version' => 'internal.core.v1', 'status' => 'queued', 'conversation_id' => conversation.display_id)
      expect(first['audit_checksum']).to match(/\A[0-9a-f]{64}\z/)
      expect(first['events_url']).to eq("#{path}/#{first['id']}/events?account_id=#{account.id}")
      expect(response.headers['Location']).to end_with("#{path}/#{first['id']}?account_id=#{account.id}")
    end

    it 'uses one operation for both slugs, keeps settings separate and rejects repeated account selectors' do
      post endpoint, headers: headers, params: payload, as: :json
      id = response.parsed_body.fetch('id')
      post "/api/v2/chartwebprem/copilot/runs?account_id=#{account.id}", headers: headers, params: payload, as: :json
      expect(response.parsed_body.fetch('id')).to eq(id)
      expect(Chartwebprem::StateRecord.exists?(tenant_id: account.id)).to be(false)
      post "#{endpoint}&account_id=#{account.id}", headers: headers, params: payload, as: :json
      expect(response).to have_http_status(:bad_request)
      post endpoint, headers: headers, params: payload.merge(text: 'x' * 16.kilobytes), as: :json
      expect(response).to have_http_status(:unprocessable_content)
    end

    it 'deduplicates equivalent submissions and rejects a changed request' do
      post endpoint, headers: headers, params: payload, as: :json
      first = response.parsed_body
      expect do
        post endpoint, headers: headers, params: payload.merge(tasks: payload[:tasks].to_a.reverse.to_h), as: :json
      end.not_to have_enqueued_job(CopilotSidecarJob)
      expect(response.parsed_body).to eq(first)

      post endpoint, headers: headers, params: payload.merge(tasks: { summarize: [] }), as: :json
      expect(response).to have_http_status(:conflict)
      expect(CopilotSidecarRun.count).to eq(1)
    end

    it 'rejects a missing key, a malformed account selector and an unsupported schema without enqueuing' do
      post endpoint, headers: headers.except('Idempotency-Key'), params: payload, as: :json
      expect(response).to have_http_status(:unprocessable_content)
      post "#{path}?account_id[]=#{account.id}", headers: headers, params: payload, as: :json
      expect(response).to have_http_status(:bad_request)
      post endpoint, headers: headers, params: payload.merge(version: 'internal.core.v2'), as: :json
      expect(response).to have_http_status(:unprocessable_content)
      expect(CopilotSidecarRun.count).to eq(0)
      expect(CopilotSidecarJob).not_to have_been_enqueued
    end

    it 'uses the normal API token and Captain feature gates' do
      token = { 'Authorization' => "Bearer #{user.access_token.token}", 'Idempotency-Key' => 'token-1' }
      post endpoint, headers: token, params: payload, as: :json
      expect(response).to have_http_status(:accepted)
      account.disable_features!('captain_tasks')
      post endpoint, headers: headers, params: payload, as: :json
      expect(response).to have_http_status(:forbidden)
    end

    it 'keeps the same key independent in different tenants' do
      post endpoint, headers: headers, params: payload, as: :json
      first_id = response.parsed_body.fetch('id')
      other = create(:account)
      other.enable_features!('captain_tasks')
      create(:account_user, account: other, user: user, role: :administrator)
      other_conversation = create(:conversation, account: other)
      post "#{path}?account_id=#{other.id}", headers: headers, params: payload.merge(conversation_id: other_conversation.display_id), as: :json

      expect(response).to have_http_status(:accepted)
      expect(response.parsed_body.fetch('id')).not_to eq(first_id)
      get "#{path}/#{first_id}/events?account_id=#{other.id}", headers: headers
      expect(response).to have_http_status(:not_found)
    end

    it 'refuses unauthenticated requests, nonmembers and agents without conversation access' do
      post endpoint, params: payload, as: :json
      expect(response).to have_http_status(:unauthorized)
      outsider = create(:user).create_new_auth_token
      post endpoint, headers: outsider.merge('Idempotency-Key' => 'test'), params: payload, as: :json
      expect(response).to have_http_status(:unauthorized)
      agent = create(:user, account: account)
      post endpoint, headers: agent.create_new_auth_token.merge('Idempotency-Key' => 'test'), params: payload, as: :json
      expect(response).to have_http_status(:unauthorized)
      expect(CopilotSidecarRun.count).to eq(0)
    end

    it 'does not claim to have queued a request if storage is unavailable' do
      allow(CopilotSidecarRun).to receive(:find_or_create_by!).and_raise(ActiveRecord::ConnectionTimeoutError)
      post endpoint, headers: headers, params: payload, as: :json
      expect(response).to have_http_status(:service_unavailable)
      expect(response.parsed_body).to include('code' => 'R21_STORE_UNAVAILABLE', 'retryable' => true, 'degraded_fallback_used' => false)
      expect(CopilotSidecarJob).not_to have_been_enqueued
    end

    it 'falls back when the queue adapter rejects the job without raising an exception' do
      allow(CopilotSidecarJob).to receive(:perform_later).and_return(false)
      post endpoint, headers: headers, params: payload, as: :json
      expect(response.parsed_body['checkpoints'].last).to include('status' => 'degraded', 'code' => 'R21_QUEUE_UNAVAILABLE')
    end

    it 'records a manual fallback once when the queue cannot accept a job' do
      expect(CopilotSidecarJob).to receive(:perform_later).once.and_raise(ConnectionPool::TimeoutError)
      post endpoint, headers: headers, params: payload, as: :json
      first = response.parsed_body
      expect(first['status']).to eq('degraded')
      expect(first['checkpoints'].last).to include(
        'code' => 'R21_QUEUE_UNAVAILABLE', 'action' => 'review_conversation', 'degraded_fallback_used' => true, 'retryable' => true,
        'correlation_id' => "r21-f01-#{first['id']}"
      )
      post endpoint, headers: headers, params: payload, as: :json
      expect(response.parsed_body).to eq(first)
    end
  end

  describe 'reading progress' do
    let(:first) { response.parsed_body }

    before { post endpoint, headers: headers, params: payload, as: :json }

    it 'limits snapshots, events and idempotency replays to the requesting agent' do
      other = create(:user, account: account, role: :administrator).create_new_auth_token
      events_url = first.fetch('events_url')
      get response.headers['Location'], headers: other
      expect(response).to have_http_status(:not_found)
      get events_url, headers: other
      expect(response).to have_http_status(:not_found)
      post endpoint, headers: other.merge('Idempotency-Key' => 'client-1'), params: payload, as: :json
      expect(response).to have_http_status(:conflict)
      expect(response.parsed_body.keys).to eq(['error'])
    end

    it 'rechecks current conversation permissions before returning events' do
      user.account_users.find_by!(account: account).update!(role: :agent)
      get first.fetch('events_url'), headers: headers
      expect(response).to have_http_status(:unauthorized)
    end

    it 'rejects corrupted progress without returning stored results' do
      run = CopilotSidecarRun.find(first['id'])
      run.checkpoints.first['message'] = 'tampered data'
      run.save!
      get first.fetch('events_url'), headers: headers
      expect(response).to have_http_status(:conflict)
      expect(response.parsed_body).to eq('error' => 'invalid_checkpoint')
    end

    it 'returns a reconnect interval while waiting and rejects an impossible cursor' do
      get first.fetch('events_url'), headers: headers.merge('Last-Event-ID' => '1')
      expect(response.body).to eq("retry: 1000\n\n")
      expect(response.headers['Cache-Control']).to include('no-store')
      get first.fetch('events_url'), headers: headers.merge('Last-Event-ID' => '999')
      expect(response).to have_http_status(:unprocessable_content)
    end

    it 'replays only unseen checkpoints and terminates the stream after the last one' do
      allow(Captain::SummaryService).to receive(:new).and_return(instance_double(Captain::SummaryService, perform: { message: 'Summary' }))
      reply = instance_double(Captain::ReplySuggestionService, perform: { message: "Draft\nreply text" })
      allow(Captain::ReplySuggestionService).to receive(:new).and_return(reply)
      perform_enqueued_jobs(only: CopilotSidecarJob)
      events_url = first.fetch('events_url')
      get response.headers['Location'], headers: headers
      events = response.parsed_body.fetch('checkpoints')
      expect(events.pluck('status')).to eq(%w[queued running running completed])
      expect(events.pluck('message').compact).to eq(['Summary', "Draft\nreply text"])
      get events_url, headers: headers.merge('Last-Event-ID' => '2')
      expect(response.media_type).to eq('text/event-stream')
      expect(response.body.scan(/^event: (.*)$/).flatten).to eq(['com.meridian.r21.ts_ai_agent_co_pilot_sidecar.v1'] * 2)
      expect(response.body.scan(/^id: (.*)$/).flatten).to eq(%w[3 4])
      expect(response.body.lines.grep(/^data: /).map { |line| JSON.parse(line.delete_prefix('data: ')) }).to eq(events.last(2))
      get events_url, headers: headers.merge('Last-Event-ID' => '4')
      expect(response).to have_http_status(:no_content)
    end
  end
end
