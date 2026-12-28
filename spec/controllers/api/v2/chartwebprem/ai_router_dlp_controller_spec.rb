require 'rails_helper'

RSpec.describe 'R38 routing and data protection', type: :request do
  let(:account) { create(:account) }
  let(:host) { create(:user, account: account, role: :administrator) }
  let(:gateway) { instance_double(Chartwebprem::RoutingProvider, endpoint: URI('https://r38.example.test/v1/chat/completions')) }
  let(:models) { [{ id: 'fast', cost_per_1k: 0.1, latency_ms: 40, quality_score: 0.9 }] }
  let(:policy) do
    { schema_version: 1, name: 'Support', models: ['fast'], dlp_mode: 'redact', max_cost_per_1k: 0.25, max_latency_ms: 100, min_quality: 0.7 }
  end
  let(:prompt) { 'unique-record alice@example.com 4532015112830366 BEARER abcdefghijklmnopqrstuvwxyz sk-proj_ai123456789' }
  let(:catalog) { { account.id => { max_cost_per_1k: 0.3, models: models } }.to_json }
  let(:url) { '/api/v2/chartwebprem/r38-unified-ai-router-dlp-guardrails/policies' }

  around do |example|
    with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32), 'CHARTWEBPREM_R38_CATALOG' => catalog) { example.run }
  end

  before do
    allow(Chartwebprem::RoutingProvider).to receive(:new).and_return(gateway)
  end

  def save_policy(data = policy, user = host)
    post "#{url}?account_id=#{account.id}", params: data, headers: user.create_new_auth_token.merge('Idempotency-Key' => 'support'), as: :json
    response.parsed_body['id']
  end

  def submit(id, text: prompt, tenant: account, extra: {})
    path = "/api/v2/chartwebprem/ai-router-dlp/policies/#{id}/completions?account_id=#{tenant.id}"
    post path, params: { schema_version: 1, expected_version: 1, prompt: text }.merge(extra),
               headers: host.create_new_auth_token.merge('Idempotency-Key' => 'one-completion'), as: :json
  end

  def stored
    [Chartwebprem::StateRecord.pluck(:payload), Chartwebprem::AuditChainEntry.pluck(:payload), Chartwebprem::OutboxEvent.pluck(:payload)].to_json
  end

  it 'rejects caller prices, duplicate models, malformed budgets, unknown models and policy overrides' do
    [{ models: models }, { models: %w[fast fast] }, { max_cost_per_1k: 0.31 }, { max_cost_per_1k: '0.1' }, { models: ['unknown'] }].each do |bad|
      save_policy(policy.merge(bad))
      expect(response).to have_http_status(:bad_request)
    end
    submit(save_policy, extra: { dlp_mode: 'redact', model: 'another' })
    expect(response).to have_http_status(:bad_request)
    expect(Chartwebprem::OutboxEvent.count).to eq(0)
  end

  it 'blocks protected content before a trace, external call, or stored retry' do
    submit(save_policy(policy.merge(dlp_mode: 'block')))
    expect(response).to have_http_status(:bad_request)
    expect(Chartwebprem::OutboxEvent.count).to eq(0)
    expect(stored).not_to include('unique-record')
    expect(response.body).not_to include('alice')
  end

  it 'redacts before transport, output and logs and replays the receipt without resending' do
    id = save_policy
    expect(gateway).to receive(:call).once.with(model: 'fast',
                                                text: 'unique-record [REDACTED:EMAIL] [REDACTED:CREDIT_CARD] [REDACTED:API_KEY] [REDACTED:API_KEY]')
                                     .and_return('reply to joe@example.com')
    submit(id)
    expect(response.parsed_body).to include('content' => 'reply to [REDACTED:EMAIL]', 'status' => 'delivered')
    expect(request.filtered_parameters.to_s).not_to include('unique-record')
    submit(id)
    expect(response.parsed_body).to include('replayed' => true)
    submit(id, text: 'different')
    expect(response).to have_http_status(:conflict)
    expect(stored).not_to match(/unique-record|alice|joe@|453201|sk-proj|abcdefghi/)
    expect(Chartwebprem::OutboxEvent.sole.attempts).to eq(1)
  end

  it 'rejects infeasible constraints and refuses an altered receipt' do
    save_policy(policy.merge(max_latency_ms: 39))
    expect(response).to have_http_status(:bad_request)
    id = save_policy
    allow(gateway).to receive(:call).and_return('ok')
    submit(id)
    event = Chartwebprem::OutboxEvent.sole
    event.update!(payload: event.payload.merge('model' => 'substituted'))
    submit(id)
    expect(response).to have_http_status(:conflict)
    expect(gateway).to have_received(:call).once
  end

  it 'limits retries after timeouts and retains one trace without content' do
    id = save_policy
    allow(gateway).to receive(:call).and_raise(Chartwebprem::RoutingProvider::Unavailable)
    submit(id)
    expect(response).to have_http_status(:service_unavailable)
    expect(response.parsed_body).to include('code' => 'OWN04_PROVIDER_UNAVAILABLE', 'retryable' => true, 'fallback' => 'manual')
    submit(id)
    expect(response).to have_http_status(:conflict)
    travel_to(5.seconds.from_now) { submit(id) }
    expect(Chartwebprem::OutboxEvent.sole.attempts).to eq(2)
    expect(stored).not_to include('unique-record')
    expect(gateway).to have_received(:call).with(model: 'fast', text: a_string_matching(/\Aunique-record \[REDACTED:EMAIL\]/)).twice
  end

  it 'stops stale policy versions, cross-account use, revoked roles and catalog changes' do
    id = save_policy
    submit(id, extra: { expected_version: 2 })
    expect(response).to have_http_status(:conflict)
    other = create(:account)
    create(:account_user, account: other, role: :administrator, user: host)
    with_modified_env('CHARTWEBPREM_R38_CATALOG' => { other.id => { models: models, max_cost_per_1k: 0.3 } }.to_json) do
      submit(id, tenant: other)
      expect(response).to have_http_status(:not_found)
    end
    models.first[:latency_ms] = 200
    with_modified_env('CHARTWEBPREM_R38_CATALOG' => { account.id => { models: models, max_cost_per_1k: 0.3 } }.to_json) do
      submit(id)
      expect(response).to have_http_status(:conflict)
    end
    host.account_users.find_by!(account: account).update!(role: :agent)
    submit(id)
    expect(response).to have_http_status(:forbidden)
    expect(Chartwebprem::OutboxEvent.count).to eq(0)
  end
end
