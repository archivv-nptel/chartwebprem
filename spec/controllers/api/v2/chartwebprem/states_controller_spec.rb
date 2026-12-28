require 'rails_helper'

RSpec.describe 'ChartWebPrem configuration', type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:secret) { SecureRandom.hex(32) }
  let(:headers) { admin.create_new_auth_token.merge('Idempotency-Key' => 'unique-1') }
  let(:root) { '/api/v2/chartwebprem' }
  let(:payload) { { entity_key: 'workflow.1', payload: { nodes: %w[a b], edges: [%w[a b]] } } }
  let(:repository) do
    Chartwebprem::Persistence::ActiveRecordRepository.new(tenant_id: account.id, actor_id: admin.id, feature_id: 'R21-F01', signing_secret: secret)
  end

  around { |example| with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => secret) { example.run } }

  def path(slug = 'copilot', tenant = account)
    "#{root}/#{slug}?account_id=#{tenant.id}"
  end

  def submit(body = payload, credentials = headers, url = path)
    post url, params: body, headers: credentials, as: :json
  end

  it 'resolves every dedicated path and alias to a fixed feature and never to a missing action' do
    get path('catalog'), headers: headers
    expect(response).to have_http_status(:ok)
    features = response.parsed_body.fetch('features')
    expect(features.pluck('id')).to eq((1..80).map { |i| format('R21-F%02d', i) })
    paths = features.flat_map { |feature| feature.values_at('path', 'alias') }
    expect(paths.uniq.size).to eq(160)
    features.each do |feature|
      feature.values_at('path', 'alias').each do |slug|
        route = Rails.application.routes.recognize_path("#{root}/#{slug}", method: :post)
        expect(route).to include(controller: 'api/v2/chartwebprem/states', action: 'create', feature_id: feature['id'])
      end
    end
  end

  it 'rejects missing authentication, spoofed roles, bots and regular agents' do
    submit(payload, { 'x-actor-roles' => 'administrator' })
    expect(response).to have_http_status(:unauthorized)
    expect(response.headers['Cache-Control']).to include('no-store')
    agent = create(:user, account: account, role: :agent)
    submit(payload, agent.create_new_auth_token.merge('x-actor-roles' => 'administrator'))
    expect(response).to have_http_status(:forbidden)
    bot = create(:agent_bot, account: account)
    submit(payload, { 'Authorization' => "Bearer #{bot.access_token.token}" })
    expect(response).to have_http_status(:unauthorized)
    expect(Chartwebprem::StateRecord.where(tenant_id: account.id).count).to eq(0)
  end

  it 'fails closed without a usable signing secret' do
    with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => ' ') { submit }
    expect(response).to have_http_status(:service_unavailable)
    expect(response.headers['Cache-Control']).to include('no-store')
    expect(Chartwebprem::UsageLedger.where(tenant_id: account.id).count).to eq(0)
  end

  it 'uses the selected membership for API tokens and rejects mismatched tenant or actor headers' do
    account.enable_features!('api_and_webhooks')
    second = create(:account)
    second.enable_features!('api_and_webhooks')
    create(:account_user, user: admin, account: second, role: :administrator)
    token = { 'Authorization' => "Bearer #{admin.access_token.token}", 'Idempotency-Key' => 'key' }
    submit(payload, token, path('copilot', second))
    expect(response).to have_http_status(:created)
    id = response.parsed_body.fetch('id')
    get path("copilot/#{id}"), headers: token
    expect(response).to have_http_status(:not_found)
    submit(payload, token.merge('x-tenant-id' => second.id.to_s))
    expect(response).to have_http_status(:forbidden)
    submit(payload, token.merge('x-actor-id' => '0'))
    expect(response).to have_http_status(:forbidden)
    submit(payload, token)
    expect(response).to have_http_status(:created)
    expect(Chartwebprem::StateRecord.where(tenant_id: [account.id, second.id]).pluck(:tenant_id)).to contain_exactly(account.id, second.id)
  end

  it 'rejects ambiguous account, missing key, unexpected fields and malformed graphs before writing' do
    submit(payload, headers, "#{path}&account_id=#{account.id}")
    expect(response).to have_http_status(:bad_request)
    submit(payload, headers.except('Idempotency-Key'))
    expect(response).to have_http_status(:bad_request)
    [payload.merge(tenant_id: 1), payload.merge(payload: []), payload.merge(entity_key: 'x x'),
     payload.merge(payload: { nodes: %w[a b], edges: [%w[a b], %w[b a]] })].each do |body|
      submit(body)
      expect(response).to have_http_status(:bad_request)
    end
    expect(Chartwebprem::StateRecord.where(tenant_id: account.id).count).to eq(0)
  end

  it 'rejects invalid jsonb keys, nested null bytes and excessive depth before persistence' do
    deep = 33.times.reduce('end') { |child, _| [child] }
    [{ "a\0" => 1 }, { nested: ["b\0c"] }, { nested: deep }].each do |invalid|
      submit(payload.merge(payload: invalid))
      expect(response).to have_http_status(:bad_request)
    end
    expect(Chartwebprem::StateRecord.where(tenant_id: account.id).count).to eq(0)
    expect(Chartwebprem::IdempotencyRecord.where(tenant_id: account.id).count).to eq(0)
  end

  it 'returns a retry interval across aliases when the tenant bucket is exhausted' do
    limiter = Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
    freeze_time do
      expect(limiter.allow?(account.id, cost: 120)).to be(true)
      get path('ts-ai-agent-co-pilot-sidecar'), headers: headers
      expect(response).to have_http_status(:too_many_requests)
      expect(response.headers['Retry-After']).to eq('1')
      expect(response.headers['Cache-Control']).to include('no-store')
      travel 1.second
      get path, headers: headers
      expect(response).to have_http_status(:ok)
    end
  end

  it 'deduplicates equivalent JSON across aliases and rejects changed content, entity or actor' do
    submit
    expect(response).to have_http_status(:created)
    id = response.parsed_body.fetch('id')
    submit(payload.merge(payload: payload[:payload].to_a.reverse.to_h), headers, path('ts-ai-agent-co-pilot-sidecar'))
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.fetch('id')).to eq(id)
    submit(payload.merge(payload: { name: 'changed' }))
    expect(response).to have_http_status(:conflict)
    submit(payload, headers.merge('Idempotency-Key' => 'another'))
    expect(response).to have_http_status(:conflict)
  end

  it 'rejects another administrator replaying a key without writing to the ledger' do
    submit
    other = create(:user, account: account, role: :administrator)
    submit(payload, other.create_new_auth_token.merge('Idempotency-Key' => 'unique-1'))
    expect(response).to have_http_status(:conflict)
    expect(repository.total_usage).to eq(1)
    expect(Chartwebprem::AuditChainEntry.where(tenant_id: account.id).count).to eq(1)
  end

  it 'guards state and stream reads by feature, version and current membership' do
    submit
    id = response.parsed_body.fetch('id')
    get path("omnichannel/#{id}"), headers: headers
    expect(response).to have_http_status(:not_found)
    get path("copilot/#{id}/stream"), headers: headers
    expect(response.media_type).to eq('text/event-stream')
    expect(response.body).to include("id: 1\nevent: configuration")
    expect(response.body).not_to include('payload')
    get path("copilot/#{id}/stream"), headers: headers.merge('Last-Event-ID' => '1')
    expect(response.body).to eq("retry: 5000\n\n")
    get path("copilot/#{id}/stream"), headers: headers.merge('Last-Event-ID' => '2')
    expect(response).to have_http_status(:bad_request)
    admin.account_users.find_by!(account: account).update!(role: :agent)
    get path("copilot/#{id}"), headers: headers
    expect(response).to have_http_status(:forbidden)
  end

  it 'checks versions, never resurrects deleted data and retains usage and verifiable metadata' do
    submit
    id = response.parsed_body.fetch('id')
    url = path("copilot/#{id}")
    change = { expected_version: 1, status: 'degraded', payload: { name: 'revised' } }
    patch url, params: change, headers: headers, as: :json
    expect(response.parsed_body).to include('version' => 2, 'status' => 'degraded')
    patch url, params: change, headers: headers, as: :json
    expect(response).to have_http_status(:conflict)
    delete url, params: { expected_version: 1 }, headers: headers, as: :json
    expect(response).to have_http_status(:conflict)
    delete url, params: { expected_version: 2 }, headers: headers, as: :json
    expect(response).to have_http_status(:no_content)
    submit
    expect(response).to have_http_status(:conflict)
    get path, headers: headers
    expect(response.parsed_body).to eq('items' => [], 'usage' => 2)
    expect(repository.verify_audit!).to eq(Chartwebprem::AuditChainEntry.find_by!(tenant_id: account.id, sequence: 3).entry_hash)
  end

  it 'omits configuration text from audit metadata or let an ordinary destroy refund usage' do
    submit(payload.merge(payload: { name: 'revised' }))
    expect(Chartwebprem::AuditChainEntry.where(tenant_id: account.id).pluck(:payload).to_json).not_to include('revised')
    expect { Chartwebprem::UsageLedger.find_by!(tenant_id: account.id).destroy! }.to raise_error(ActiveRecord::ReadOnlyRecord)
  end

  it 'rolls back the state and receipt if the audit write fails' do
    allow(Chartwebprem::AuditChainEntry).to receive(:where).and_raise(ActiveRecord::ConnectionTimeoutError)
    submit
    expect(response).to have_http_status(:service_unavailable)
    expect(Chartwebprem::StateRecord.where(tenant_id: account.id).count).to eq(0)
    expect(Chartwebprem::UsageLedger.where(tenant_id: account.id).count).to eq(0)
    expect(Chartwebprem::IdempotencyRecord.where(tenant_id: account.id).count).to eq(0)
  end

  it 'refuses a malformed audit key list without writing state or leaking credentials' do
    with_modified_env('CHARTWEBPREM_RETIRED_AUDIT_KEYS' => "[#{secret}") { submit }
    expect(response).to have_http_status(:service_unavailable)
    expect(response.body).not_to include(secret)
    expect(Chartwebprem::StateRecord.exists?(tenant_id: account.id)).to be(false)
  end

  it 'rolls back with an unknown audit key and continues the original chain once the key is restored' do
    submit
    url = path("copilot/#{response.parsed_body.fetch('id')}")
    change = { expected_version: 1, payload: { queue: 'priority' }, status: 'active' }
    rotated = SecureRandom.hex(40)
    with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => rotated) do
      patch url, params: change, headers: headers, as: :json
      expect(response).to have_http_status(:conflict)
      expect(repository.total_usage).to eq(1)
      with_modified_env('CHARTWEBPREM_RETIRED_AUDIT_KEYS' => [secret].to_json) do
        patch url, params: change, headers: headers, as: :json
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.fetch('version')).to eq(2)
        principal = Chartwebprem::AuthGuard::Principal.new(tenant_id: account.id, actor_id: admin.id)
        reader = Chartwebprem::CompositionRoot.build_repository(principal: principal, feature_id: 'R21-F01')
        expect(reader.verify_audit!).to eq(Chartwebprem::AuditChainEntry.find_by!(tenant_id: account.id, sequence: 2).entry_hash)
      end
    end
  end
end
