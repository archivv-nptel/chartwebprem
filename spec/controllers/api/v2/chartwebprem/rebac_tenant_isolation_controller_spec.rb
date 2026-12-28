require 'rails_helper'

RSpec.describe 'OWN-19 relationship enforcement', type: :request do
  let(:account) { create(:account) }
  let(:host) { create(:user, account: account, role: :administrator) }
  let(:ticket) { create(:conversation, account: account) }
  let(:path) { "/api/v1/accounts/#{account.id}/conversations/#{ticket.display_id}" }
  let(:gateway) { instance_double(Chartwebprem::AuthzedClient) }
  let(:preview) { '/api/v2/chartwebprem/r22-authzed-rebac-tenant-isolation/previews' }
  let(:tuple) { { schema_version: 1, subject: 'user:1', relation: 'read', object_type: 'conversation', object_id: '42' } }
  let(:allowed) { { token: 'zed-read', allowed: true } }
  let(:denied) { { token: 'zed-revoked', allowed: false } }

  before do
    allow(Chartwebprem::AuthzedClient).to receive(:new).and_return(gateway)
  end

  around do |example|
    with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32), 'CHARTWEBPREM_AUTHZED_ACCOUNTS' => account.id.to_s) { example.run }
  end

  def send_tuple(data, action = '', user = host)
    post "#{preview}#{action}?account_id=#{account.id}", params: data, headers: user.create_new_auth_token.merge('Idempotency-Key' => 'tuple'),
                                                         as: :json
  end

  it 'requires an unambiguous grant with a bounded consistency token' do
    wire = Chartwebprem::AuthzedProtocol
    client = Chartwebprem::AuthzedClient.allocate
    request = wire.request(account.id, host.id, ticket, 'write')
    stub = instance_double(GRPC::ClientStub)
    allow(client).to receive_messages(stub: stub, metadata: {})
    valid = wire::RESPONSE.new(checked_at: { token: 'fresh' }, permissionship: 2)
    conditional = wire::RESPONSE.new(checked_at: { token: 'caveat' }, permissionship: 3)
    allow(stub).to receive(:request_response).and_return(valid, conditional, wire::RESPONSE.new(permissionship: 2))
    expect(client.check(request)).to eq(allowed: true, token: 'fresh')
    expect(client.check(request)).to eq(allowed: false, token: 'caveat')
    expect { client.check(request) }.to raise_error(Chartwebprem::AuthzedClient::Unavailable)
  end

  it 'does not cache a grant or trust identity, object or consistency overrides' do
    calls = []
    allow(gateway).to receive(:check) do |input|
      calls << input
      input.resource.object_type == 'conversation' && calls.length > 2 ? denied : allowed
    end
    get path, headers: host.create_new_auth_token
    expect(response).to have_http_status(:ok)
    2.times do
      get path, params: { user_id: 7, consistency: 'stale' }, headers: host.create_new_auth_token
      expect(response).to have_http_status(:forbidden)
    end
    requests = calls.select { |input| input.resource.object_type == 'conversation' }
    expect(requests.size).to eq(2)
    expect(requests.last.consistency.fully_consistent).to be(true)
    expect(requests.last.subject.object['object_id']).to eq("#{account.id}:#{host.id}")
    expect(requests.last.resource['object_id']).to eq("#{account.id}:#{ticket.id}")
  end

  it 'rechecks a write at the resource boundary, including nested message posts' do
    allow(gateway).to receive(:check) { |input| input.resource.object_type == 'conversation' ? denied : allowed }
    post "#{path}/messages", params: { content: 'not authorized' }, headers: host.create_new_auth_token
    expect(response).to have_http_status(:forbidden)
    expect(ticket.messages.count).to eq(0)
    post "#{path}/toggle_status", headers: host.create_new_auth_token
    expect(response).to have_http_status(:forbidden)
    expect(ticket.reload).to be_open
  end

  it 'revalidates membership and authorization after a worker reacquires a resource' do
    member = account.account_users.find_by!(user_id: host.id)
    guard = Chartwebprem::RelationshipGuard.new(account, member)
    allow(gateway).to receive(:check).and_return(allowed, denied)
    expect(guard.authorize!(ticket, 'read')).to eq('zed-read')
    expect { guard.authorize!(ticket, 'write') }.to raise_error(Chartwebprem::RuntimePrimitives::ForbiddenError)
    member.destroy!
    expect { guard.authorize!(ticket, 'read') }.to raise_error(Chartwebprem::RuntimePrimitives::ForbiddenError)
    expect(gateway).to have_received(:check).twice
  end

  it 'opens an isolated breaker and never downgrades writes to standalone RBAC' do
    allow(gateway).to receive(:check).and_raise(Chartwebprem::AuthzedClient::Unavailable)
    6.times do
      post "#{path}/toggle_status", headers: host.create_new_auth_token
      expect(response).to have_http_status(:service_unavailable)
    end
    expect(response.parsed_body).to include('code' => 'OWN19_PROVIDER_UNAVAILABLE')
    expect(gateway).to have_received(:check).exactly(5).times
    expect(ticket.reload).to be_open
  end

  it 'isolates administrator simulations from live grants and records attempted tenant crossings' do
    allow(gateway).to receive(:check) { |input| input.resource.object_type == 'conversation' ? denied : allowed }
    send_tuple(tuple)
    expect(response).to have_http_status(:created)
    send_tuple(tuple)
    expect(response).to have_http_status(:ok)
    send_tuple(tuple, '/check')
    expect(response.parsed_body).to include('allowed' => true, 'preview' => true)
    send_tuple(tuple.merge(requested_tenant_id: 'another'), '/check')
    expect(response).to have_http_status(:forbidden)
    expect(response.parsed_body.fetch('incident_id')).to be_present
    get path, headers: host.create_new_auth_token
    expect(response).to have_http_status(:forbidden)
  end

  it 'commits one invalidation and refuses the worker write after publisher revocation' do
    allow(gateway).to receive(:check).and_return(allowed)
    with_modified_env('CHARTWEBPREM_AUTHZED_PUBLISHER_ID' => host.id.to_s) do
      2.times { send_tuple({ schema_version: 1, zed_token: 'opaque-token' }, '/invalidations') }
      row = Chartwebprem::RelationshipInvalidationJob.events.sole
      expect(row.payload.to_json).not_to include('opaque-token')
      host.account_users.find_by!(account: account).update!(role: :agent)
      Chartwebprem::RelationshipInvalidationJob.perform_now(row.id)
      expect(row.reload.status).to eq('cancelled')
      expect(Redis::Alfred.get(Chartwebprem::RelationshipGuard.revision_key(account.id))).to be_nil
    end
  end

  it 'flushes cached denials after a committed relationship change' do
    allow(gateway).to receive(:check).and_return(allowed, denied, allowed)
    get path, headers: host.create_new_auth_token
    expect(response).to have_http_status(:forbidden)
    with_modified_env('CHARTWEBPREM_AUTHZED_PUBLISHER_ID' => host.id.to_s) do
      send_tuple({ schema_version: 1, zed_token: 'zed-new' }, '/invalidations')
      expect(response).to have_http_status(:created)
      row = Chartwebprem::RelationshipInvalidationJob.events.sole
      2.times { Chartwebprem::RelationshipInvalidationJob.perform_now(row.id) }
      expect(row.reload.attempts).to eq(1)
    end
    get path, headers: host.create_new_auth_token
    expect(response).to have_http_status(:ok)
  end

  it 'keeps standalone checks local and rejects foreign accounts and malformed previews' do
    with_modified_env('CHARTWEBPREM_AUTHZED_ACCOUNTS' => '') do
      get path, headers: host.create_new_auth_token
      expect(response).to have_http_status(:ok)
      send_tuple(tuple.merge(tenant_id: account.id.to_s))
      expect(response).to have_http_status(:bad_request)
      send_tuple(tuple, '', create(:user, account: create(:account), role: :administrator))
      expect(response.status).to be_in([401, 403, 404])
      expect(Chartwebprem::AuthzedClient).not_to have_received(:new)
    end
  end
end
