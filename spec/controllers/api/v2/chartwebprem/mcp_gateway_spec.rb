require 'rails_helper'

RSpec.describe 'MCP invocations', type: :request do
  let(:account) { create(:account) }
  let(:actor) { create(:user, account: account, role: :administrator) }
  let(:reviewer) { create(:user, account: account, role: :administrator) }
  let(:issuer) { OpenSSL::PKey::RSA.generate(2048) }
  let(:adapter) { instance_double(Chartwebprem::ContractTransport, endpoint: URI('https://mcp.example.org')) }
  let(:args) { { 'ticket' => { 'priority' => 'high' } } }
  let(:schema) { object('ticket', object('priority', 'type' => 'string', 'enum' => %w[high low])) }
  let(:tool) { { inputSchema: schema, outputSchema: object('ok', 'type' => 'boolean'), mutating: true, version: 1 } }
  let(:tools) { { 'update' => tool, 'check' => tool.merge(mutating: false) } }
  let(:payload) { { name: 'update', version: 1, arguments: args } }
  let(:input) { { schema_version: 1, jsonrpc: '2.0', id: 7, method: 'tools/call', params: payload } }
  let(:rows) { Chartwebprem::StateRecord.where(tenant_id: account.id, feature_id: 'operations.R21-F12') }

  around do |example|
    with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32), 'CHARTWEBPREM_MCP_R22_PUBLIC_KEY' => issuer.public_key.to_pem,
                      'CHARTWEBPREM_MCP_CATALOG' => { account.id => tools }.to_json) { example.run }
  end

  before { allow(Chartwebprem::ContractTransport).to receive(:new).with('MCP_R38').and_return(adapter) }

  def object(key, value)
    { 'type' => 'object', 'required' => [key], 'properties' => { key => value }, 'additionalProperties' => false }
  end

  def path(suffix = '', slug = 'mcp-gateway')
    "/api/v2/chartwebprem/#{slug}/invocations#{suffix}?account_id=#{account.id}"
  end

  def capability(user = actor, action = 'invoke', resource = 'update@1', **custom)
    claims = { iss: 'R22', aud: 'R38', sub: user.id.to_s, tenant_id: account.id.to_s, scope: action, resource: resource,
               contract: 'contracts.mcp.gateway.v1', iat: Time.current.to_i, exp: 2.minutes.from_now.to_i }
    JWT.encode(claims.merge(custom), issuer, 'RS256')
  end

  def headers(user = actor, token = capability)
    user.create_new_auth_token.merge('Idempotency-Key' => 'call-1', 'X-R22-Capability' => token)
  end

  def submit(body = input, auth = headers)
    post path, params: body, headers: auth, as: :json
  end

  def read_call
    submit(input.merge(params: payload.merge(name: 'check')), headers(actor, capability(actor, 'invoke', 'check@1')))
  end

  def decide(user = reviewer, action = 'approved', version = 1)
    id = rows.first!.id
    post path("/#{id}/decision"), params: { schema_version: 1, decision: action, expected_version: version },
                                  headers: headers(user, capability(user, action, id)), as: :json
  end

  def respond_with(data)
    allow(adapter).to receive(:post) do |body, request_headers, **options|
      id = request_headers.fetch('Idempotency-Key')
      raise unless JSON.parse(body)['id'] == id && options[:destination].present?

      { 'jsonrpc' => '2.0', 'id' => id }.merge(data)
    end
  end

  it 'lists only configured tools on the extended route and rejects invalid requests' do
    post path('', 'typed-mcp-server-tool-schema-contract'), params: input.merge(method: 'tools/list', params: {}), headers: headers, as: :json
    expect(response.parsed_body.dig('result', 'tools').pluck('name')).to eq(%w[update check])
    submit(input.merge(method: 'debug'))
    expect(response.parsed_body.dig('error', 'code')).to eq(-32_601)
    submit(input.merge(jsonrpc: '1.0'))
    expect(response.parsed_body.dig('error', 'code')).to eq(-32_600)
  end

  it 'rejects an unknown tool, nested schema violations and client-selected approval flags before any call' do
    [payload.merge(name: 'bad'), payload.merge(arguments: { ticket: { priority: 'low', url: 'x' } }),
     payload.merge(arguments: { ticket: { priority: 'bad' } }), payload.merge(mutating: false)].each do |params|
      submit(input.merge(params: params))
      expect(response.parsed_body.dig('error', 'code')).to eq(-32_602)
    end
    expect(rows).to be_empty
  end

  it 'denies actor, issuer, audience, tenant and expiry mismatches' do
    [capability(reviewer), capability(iss: 'R38'), capability(aud: 'elsewhere'), capability(tenant_id: 'different'),
     capability(exp: 1), 'fake'].each do |token|
      submit(input, headers(actor, token))
      expect(response).to have_http_status(:forbidden)
    end
    expect(rows).to be_empty
  end

  it 'requires a different authorized reviewer, revalidates the original caller and replays encrypted results' do
    submit
    expect(rows.first!.payload.to_json).not_to include('high')
    decide(actor)
    expect(response).to have_http_status(:forbidden)
    decide
    respond_with('result' => { 'structuredContent' => { 'ok' => true } })
    2.times { submit }
    expect(response.parsed_body.dig('result', 'invocation', 'phase')).to eq('executed')
    expect(response.parsed_body.dig('result', 'structuredContent', 'ok')).to be(true)
    expect(response.parsed_body.dig('result', 'event', 'type')).to eq(Chartwebprem::Batch3::F12McpGateway::EVENT_TYPE)
    expect(adapter).to have_received(:post).once
  end

  it 'allows inspection with a scoped capability and refuses approval after rejection' do
    submit
    id = rows.first!.id
    get path("/#{id}"), headers: headers(reviewer, capability(reviewer, 'review', id))
    expect(response.parsed_body.fetch('arguments')).to eq(args)
    decide(reviewer, 'rejected')
    decide
    expect(response).to have_http_status(:conflict)
    submit
    expect(response.parsed_body.dig('result', 'invocation', 'phase')).to eq('rejected')
  end

  it 'rejects stale approval, changed arguments and removed reviewer roles' do
    submit
    decide(reviewer, 'approved', 2)
    expect(response).to have_http_status(:conflict)
    submit(input.merge(params: payload.merge(arguments: { ticket: { priority: 'low' } })))
    expect(response).to have_http_status(:conflict)
    decide
    account.account_users.find_by!(user: reviewer).update!(role: :agent)
    submit
    expect(response).to have_http_status(:forbidden)
  end

  it 'redacts JSON-RPC provider errors and records a stable terminal outcome' do
    respond_with('error' => { 'code' => -32_100, 'message' => 'private details' })
    2.times { read_call }
    expect(response).to have_http_status(:bad_gateway)
    expect(response.parsed_body.dig('error', 'code')).to eq(-32_100)
    expect(response.body).not_to include('private details')
    expect(adapter).to have_received(:post).once
  end

  it 'rejects response substitution even when the returned content is valid' do
    respond_with('id' => 'wrong', 'result' => { 'structuredContent' => { 'ok' => true } })
    read_call
    expect(response.parsed_body.dig('error', 'code')).to eq(-32_002)
  end

  it 'does not expose invocation data to another account administrator' do
    submit
    id = rows.first!.id
    other = create(:account)
    user = create(:user, account: other, role: :administrator)
    token = capability(user, 'review', id, tenant_id: other.id.to_s)
    get path("/#{id}").sub("account_id=#{account.id}", "account_id=#{other.id}"), headers: headers(user, token)
    expect(response).to have_http_status(:not_found)
    expect(response.body).not_to include('priority')
  end

  it 'fails closed for invalid output' do
    respond_with('result' => { 'structuredContent' => { 'ok' => 'not boolean' } })
    read_call
    expect(response.parsed_body.dig('error', 'code')).to eq(-32_002)
    expect(rows.first!.payload['phase']).to eq('failed')
  end

  it 'blocks execution during degradation and recovers an expired dispatch lease' do
    registry = Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
    begin
      registry.set(account.id, true)
      read_call
      expect(response).to have_http_status(:service_unavailable)
    ensure
      registry.set(account.id, false)
    end
    allow(adapter).to receive(:post).and_raise(Chartwebprem::ContractTransport::Unavailable)
    read_call
    expect(response).to have_http_status(:service_unavailable)
    read_call
    expect(response).to have_http_status(:conflict)
    travel 31.seconds do
      respond_with('result' => { 'structuredContent' => { 'ok' => true } })
      read_call
      expect(response).to have_http_status(:ok)
    end
  end
end
