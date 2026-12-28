require 'rails_helper'

RSpec.describe 'CRM context operations', type: :request do
  let(:account) { create(:account) }
  let(:facts) { { tier: 'pro', currency: 'EUR', annual_revenue_minor: 900_000, lifecycle: 'active' } }
  let(:document) do
    { schema_version: 1, tenant_id: account.id, company_id: company.id, profile_id: profile, observed_at: 10.seconds.ago.to_i, facts: facts }
  end
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:headers) { admin.create_new_auth_token.merge('Idempotency-Key' => 'profile') }
  let(:company) { create(:company, account: account) }
  let(:contact) { create(:contact, account: account, company: company) }
  let(:ticket) { create(:conversation, account: account, contact: contact) }
  let(:key) { OpenSSL::PKey.generate_key('ED25519') }
  let(:rules) { { nodes: [{ id: 'allow', action: 'allow', condition_key: 'tier', condition_equals: 'pro' }], edges: [] } }
  let(:input) { { schema_version: 1, company_id: company.id, fields: { billing_email: 'private@example.test' }, rules: rules } }
  let(:profile) { create_profile }

  def create_profile
    post endpoint, params: input, headers: headers, as: :json
    expect(response).to have_http_status(:created)
    expect(response.body).not_to include('private@example.test')
    response.parsed_body.fetch('profile').fetch('id')
  end

  around do |example|
    with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32), 'CHARTWEBPREM_R26_PUBLIC_KEY' => key.public_to_pem,
                      'CHARTWEBPREM_R26_PUBLISHER_ID' => admin.id.to_s) { example.run }
  end

  def endpoint(path = '', slug = 'crm-sidebar')
    "/api/v2/chartwebprem/#{slug}/profiles#{path}?account_id=#{account.id}"
  end

  def publish(data = document, signer = key)
    body = data.to_json
    signature = Base64.strict_encode64(signer.sign(nil, body))
    post endpoint('/publish'), params: body,
                               headers: headers.merge('CONTENT_TYPE' => 'application/json', 'X-R26-Signature' => signature,
                                                      'Idempotency-Key' => Digest::SHA256.hexdigest(body))
  end

  def read_context
    get endpoint("/conversations/#{ticket.display_id}"), headers: headers
  end

  it 'keeps random encryption compatible with exact retries and refuses changed input and stale writes' do
    id = profile
    post endpoint('', 'r26-crm-account-context-sidebar'), params: input, headers: headers, as: :json
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.dig('profile', 'id')).to eq(id)
    post endpoint, params: input.merge(fields: { tier: 'enterprise' }), headers: headers, as: :json
    expect(response).to have_http_status(:conflict)
    patch endpoint("/#{id}"), params: { schema_version: 1, expected_version: 3, rules: {} }, headers: headers, as: :json
    expect(response).to have_http_status(:conflict)
    get endpoint('/audit'), headers: headers
    expect(response.parsed_body).to include('valid' => true, 'checked' => 1)
  end

  it 'serves only the current signed company and refuses stale, replayed or changed snapshots' do
    publish
    expect(response).to have_http_status(:created)
    publish
    expect(response).to have_http_status(:ok)
    publish(document.merge(observed_at: 1.minute.ago.to_i))
    expect(response).to have_http_status(:conflict)
    publish(document.merge(observed_at: 1.minute.from_now.to_i))
    expect(response).to have_http_status(:conflict)
    read_context
    expect(response).to have_http_status(:ok)
    expect(response.headers['Cache-Control']).to include('no-store')
    expect(response.parsed_body).to eq('company' => company.name, 'facts' => facts.stringify_keys, 'observed_at' => document[:observed_at])
  end

  it 'looks up the current company even after a contact moves' do
    publish
    read_context
    expect(response).to have_http_status(:ok)
    contact.update!(company: create(:company, account: account))
    read_context
    expect(response).to have_http_status(:not_found)
  end

  it 'fails closed after key rotation, publisher revocation or missing configuration' do
    publish
    read_context
    expect(response).to have_http_status(:ok)
    with_modified_env('CHARTWEBPREM_R26_PUBLIC_KEY' => OpenSSL::PKey.generate_key('ED25519').public_to_pem) do
      read_context
      expect(response).to have_http_status(:forbidden)
    end
    with_modified_env('CHARTWEBPREM_R26_PUBLIC_KEY' => nil) do
      read_context
      expect(response).to have_http_status(:service_unavailable)
    end
    with_modified_env('CHARTWEBPREM_R26_PUBLISHER_ID' => nil) do
      read_context
      expect(response).to have_http_status(:forbidden)
    end
  end

  it 'rejects wrong issuers, tenants, unsigned privileged fields and policy denials' do
    publish(document, OpenSSL::PKey.generate_key('ED25519'))
    expect(response).to have_http_status(:forbidden)
    publish(document.merge(tenant_id: create(:account).id))
    expect(response).to have_http_status(:forbidden)
    publish(document.merge(facts: facts.merge(api_key: 'unsafe')))
    expect(response).to have_http_status(:bad_request)
    publish(document.merge(facts: facts.merge(tier: 'trial')))
    expect(response).to have_http_status(:forbidden)
    with_modified_env('CHARTWEBPREM_R26_PUBLISHER_ID' => nil) do
      publish
      expect(response).to have_http_status(:forbidden)
    end
  end

  it 'enforces policy revisions on read and refuses expired snapshots even after a successful read' do
    publish
    redact = { nodes: [{ id: 'protect', action: 'redact', value: 'annual_revenue_minor' }], edges: [] }
    patch endpoint("/#{profile}"), params: { schema_version: 1, expected_version: 1, rules: redact }, headers: headers, as: :json
    expect(response).to have_http_status(:ok)
    read_context
    expect(response.parsed_body.fetch('facts')).not_to have_key('annual_revenue_minor')
    travel_to(6.minutes.from_now) do
      read_context
      expect(response).to have_http_status(:conflict)
    end
    delete endpoint("/#{profile}"), params: { schema_version: 1, expected_version: 2 }, headers: headers, as: :json
    expect(response).to have_http_status(:no_content)
    read_context
    expect(response).to have_http_status(:not_found)
  end

  it 'rejects foreign companies, malformed graphs, non-administrators and revoked membership' do
    post endpoint, params: input.merge(company_id: create(:company).id), headers: headers, as: :json
    expect(response).to have_http_status(:not_found)
    post endpoint, params: input.merge(rules: { edges: 4 }), headers: headers, as: :json
    expect(response).to have_http_status(:bad_request)
    get endpoint, headers: create(:user, account: account, role: :agent).create_new_auth_token
    expect(response).to have_http_status(:forbidden)
    admin.account_users.destroy_all
    get endpoint, headers: headers
    expect(response.status).to be_in([401, 403, 404])
  end

  it 'binds the unary RPC to the account and refuses revoked or cross-purpose tickets' do
    publish
    post endpoint('/ticket'), params: { schema_version: 1 }, headers: headers, as: :json
    token = response.parsed_body.fetch('ticket')
    rpc = Chartwebprem::CrmCheck.new
    call = Struct.new(:metadata).new({ 'authorization' => "Bearer #{token}" })
    frame = Google::Protobuf::BytesValue.new(value: { schema_version: 1, conversation_id: ticket.display_id }.to_json)
    expect(JSON.parse(rpc.check(frame, call).value).fetch('facts')).to eq(facts.stringify_keys)
    wrong = Chartwebprem::OperationTicket.issue('R21-F03', admin.account_users.first)
    expect { rpc.check(frame, Struct.new(:metadata).new({ 'authorization' => "Bearer #{wrong}" })) }.to raise_error(GRPC::PermissionDenied)
    admin.account_users.first.update!(role: :agent)
    expect { rpc.check(frame, call) }.to raise_error(GRPC::PermissionDenied)
  end
end
