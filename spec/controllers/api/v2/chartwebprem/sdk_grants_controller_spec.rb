require 'rails_helper'

RSpec.describe 'SDK grants on HTTP and gRPC', type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:headers) { admin.create_new_auth_token.merge('Idempotency-Key' => 'grant-1') }
  let(:input) { { schema_version: 1, name: 'Production', scopes: %w[read:conversations read:analytics write:conversations] } }
  let(:page) { { account_id: account.id, limit: 1, after_id: 0 } }
  let(:grant) { issue }
  let(:id) { grant.dig('record', 'id') }
  let(:bearer) { "Bearer #{grant.fetch('issued_token_once')}" }
  let(:call) { Struct.new(:metadata).new({ 'authorization' => bearer }) }
  let(:rpc) { Chartwebprem::SdkRpc.new }
  let(:types) { Chartwebprem::SdkProtocol::TYPES }
  let(:change) { { account_id: account.id, expected_status: 'open', status: 'resolved', request_key: 'update', id: ticket.display_id } }
  let(:ticket) { create(:conversation, account: account, status: :open) }

  around { |example| with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32)) { example.run } }

  def path(suffix = '', tenant = account, slug = 'sdk-grants')
    "/api/v2/chartwebprem/#{slug}/grants#{suffix}?account_id=#{tenant.id}"
  end

  def issue
    post path('', account, 'frozen-v1-0-openapi-grpc-typed-client-sdks'), params: input, headers: headers, as: :json
    expect(response).to have_http_status(:created)
    response.parsed_body
  end

  def invoke(name, data, token = bearer)
    post "/api/v2/chartwebprem/sdk/v1/#{name}", params: data, headers: { 'Authorization' => token }, as: :json
  end

  def revoke
    delete path("/#{id}"), params: { schema_version: 1, expected_version: 1 }, headers: headers, as: :json
    expect(response).to have_http_status(:no_content)
  end

  it 'publishes the exact schema and never reissues a token after retries or deletion' do
    get '/api/v2/chartwebprem/sdk/v1/openapi.json'
    expect(response.parsed_body).to eq(Chartwebprem::SdkGateway::SCHEMA)
    expect(grant['issued_token_once']).to be_present
    expect(response.headers['Cache-Control']).to include('no-store')
    post path, params: input, headers: headers, as: :json
    expect(response.parsed_body).to include('replayed' => true)
    expect(response.body).not_to include('issued_token_once', 'token_sha256')
    revoke
    post path, params: input, headers: headers, as: :json
    expect(response).to have_http_status(:conflict)
  end

  it 'never returns a grant for an unrelated account or allows an agent to create one' do
    other = create(:account)
    create(:account_user, account: other, user: admin, role: :administrator)
    get path("/#{id}", other), headers: headers
    expect(response).to have_http_status(:not_found)
    agent = create(:user, account: account, role: :agent)
    post path, params: input, headers: agent.create_new_auth_token.merge('Idempotency-Key' => 'other'), as: :json
    expect(response).to have_http_status(:forbidden)
  end

  it 'rotates atomically with a fresh secret, identical scopes and a replay tombstone' do
    target = path("/#{id}/rotate")
    values = { schema_version: 1, expected_version: 1, ttl_seconds: 10 }
    auth = headers.merge('Idempotency-Key' => 'rotate-1')
    post target, params: values, headers: auth, as: :json
    expect(response).to have_http_status(:bad_request)
    invoke('list_conversations', page)
    expect(response).to have_http_status(:ok)
    values[:ttl_seconds] = 3600
    post target, params: values, headers: auth, as: :json
    replacement = response.parsed_body.fetch('issued_token_once')
    expect(Chartwebprem::SdkCredential.where(tenant_id: account.id).count).to eq(1)
    post target, params: values, headers: auth, as: :json
    expect(response.parsed_body).not_to have_key('issued_token_once')
    invoke('list_conversations', page)
    expect(response).to have_http_status(:unauthorized)
    invoke('list_conversations', page, "Bearer #{replacement}")
    expect(response).to have_http_status(:ok)
  end

  it 'supports grant inspection over HTTP and gRPC with admin scope' do
    input[:scopes] = ['admin:sdk']
    invoke('verify', { account_id: account.id })
    expect(response.parsed_body.fetch('name')).to eq('Production')
    expect(rpc.inspect_grant(types.fetch('Account').new(account_id: account.id), call).scopes.to_a).to eq(['admin:sdk'])
  end

  it 'denies a revoked grant on the next page on both transports' do
    create_list(:conversation, 2, account: account)
    create(:conversation)
    invoke('list_conversations', page)
    first = response.parsed_body.fetch('items').sole
    expect(response.parsed_body.fetch('next_after_id')).to eq(first.fetch('id'))
    cursor = page.merge(after_id: first['id'])
    frame = types.fetch('Page').new(**cursor)
    expect(rpc.list_conversations(frame, call).items.first.id).to be > first['id']
    revoke
    expect { rpc.list_conversations(frame, call) }.to raise_error(GRPC::Unauthenticated)
    invoke('list_conversations', cursor)
    expect(response).to have_http_status(:unauthorized)
  end

  it 'limits campaign reads to the account and rejects wrong scopes and tenants' do
    campaign = create(:campaign, account: account)
    create(:campaign)
    invoke('list_campaigns', page)
    expect(response.parsed_body['items'].sole['label']).to eq(campaign.title)
    expect(rpc.list_campaigns(types.fetch('Page').new(**page), call).items.first.label).to eq(campaign.title)
    invoke('inspect_grant', { account_id: account.id })
    expect(response).to have_http_status(:forbidden)
    invoke('list_campaigns', page.merge(account_id: create(:account).id))
    expect(response).to have_http_status(:unauthorized)
  end

  it 'rejects an overbroad patch, a stale version and loss of admin membership' do
    changes = { schema_version: 1, expected_version: 1, scopes: ['admin:sdk'] }
    patch path("/#{id}"), params: changes, headers: headers, as: :json
    expect(response).to have_http_status(:bad_request)
    changes[:scopes] = ['read:analytics']
    patch path("/#{id}"), params: changes, headers: headers, as: :json
    expect(response).to have_http_status(:ok)
    patch path("/#{id}"), params: changes, headers: headers, as: :json
    expect(response).to have_http_status(:conflict)
    invoke('list_conversations', page)
    expect(response).to have_http_status(:forbidden)
    admin.account_users.first.destroy!
    invoke('list_campaigns', page)
    expect(response).to have_http_status(:forbidden)
  end

  it 'shares mutation receipts, validates optimistic state and prevents key reuse across transports' do
    invoke('change_status', change)
    expect(ticket.reload.status).to eq('resolved')
    expect(rpc.change_status(types.fetch('Change').new(**change), call).status).to eq('resolved')
    invoke('change_status', change.merge(status: 'pending'))
    expect(response).to have_http_status(:conflict)
    invoke('change_status', change.merge(request_key: 'another'))
    expect(response).to have_http_status(:conflict)
    expect(Chartwebprem::UsageLedger.where(feature_id: 'operations.R21-F16.changes').count).to eq(1)
  end

  it 'rolls back ticket changes when the receipt cannot be written' do
    bearer
    allow(Chartwebprem::UsageLedger).to receive(:create!).and_raise(ActiveRecord::RecordInvalid)
    invoke('change_status', change)
    expect(response).to have_http_status(:conflict)
    expect(ticket.reload.status).to eq('open')
  end

  it 'strictly bounds page input and rejects invalid credentials' do
    [{ limit: 101 }, { limit: 0 }, { limit: 1.0 }, { after_id: -1 }, { extra: 1 }, { account_id: account.id.to_s }].each do |changes|
      invoke('list_campaigns', page.merge(changes))
      expect(response).to have_http_status(:bad_request)
    end
    invoke('list_campaigns', page, 'Bearer wrong')
    expect(response).to have_http_status(:unauthorized)
  end

  it 'fails closed when the rate store goes offline and resumes with the same key' do
    bearer
    allow(Redis::Alfred).to receive(:with).and_raise(Redis::BaseError, 'offline')
    invoke('change_status', change)
    expect(response).to have_http_status(:service_unavailable)
    expect(ticket.reload.status).to eq('open')
    allow(Redis::Alfred).to receive(:with).and_call_original
    invoke('change_status', change)
    expect(response).to have_http_status(:ok)
    expect(ticket.reload.status).to eq('resolved')
  end

  it 'denies degraded access and permits administrative revocation' do
    registry = Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
    bearer
    registry.set(account.id, true)
    invoke('list_conversations', page)
    expect(response).to have_http_status(:service_unavailable)
    expect { rpc.list_conversations(types.fetch('Page').new(**page), call) }.to raise_error(GRPC::Unavailable)
    revoke
  ensure
    registry.set(account.id, false)
  end
end
