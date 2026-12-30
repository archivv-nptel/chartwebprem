# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'SCIM operator bindings', type: :request do
  let(:account) { create(:account) }
  let(:other) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:agent) { create(:user, account: account, role: :agent) }
  let(:headers) { admin.create_new_auth_token.merge('Idempotency-Key' => 'binding-1') }
  let(:issuer) { 'https://identity.example.test/operators' }
  let(:input) do
    { schema_version: 1, provider: 'oidc', issuer: issuer, user_id: agent.id, external_id: 'scim-001',
      group_mappings: { 'support' => 'editor', 'accounts' => 'viewer' } }
  end
  let(:binding_id) { bind_agent.fetch('id') }
  let(:changes) { Chartwebprem::StateRecord.where(feature_id: 'operations.R21-F27.changes', tenant_id: account.id) }
  let(:guard) { Chartwebprem::CompositionRoot.build_auth_guard(account: account) }
  let(:membership) { account.account_users.find_by!(user: agent) }

  around do |example|
    with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32), 'CHARTWEBPREM_SCIM_ENABLED' => 'true',
                      "CHARTWEBPREM_SCIM_OIDC_ISSUER_#{account.id}" => issuer,
                      "CHARTWEBPREM_SCIM_SAML2_ISSUER_#{account.id}" => issuer) { example.run }
  end

  def path(suffix = '', tenant = account, slug = 'sso-scim')
    "/api/v2/chartwebprem/#{slug}/bindings#{suffix}?account_id=#{tenant.id}"
  end

  def bind_agent
    post path('', account, 'sso-saml-oidc-scim-immutable-audit-log'), params: input, headers: headers, as: :json
    expect(response).to have_http_status(:created)
    response.parsed_body
  end

  def remove(version = 1)
    delete path("/#{binding_id}"), params: { schema_version: 1, expected_version: version }, headers: headers, as: :json
  end

  def change(groups, version = 1)
    patch path("/#{binding_id}"), params: { schema_version: 1, expected_version: version, group_mappings: groups }, headers: headers, as: :json
  end

  def audit
    Chartwebprem::Persistence::ActiveRecordRepository.new(tenant_id: account.id, actor_id: admin.id, feature_id: 'operations.R21-F27.changes',
                                                          signing_secret: Chartwebprem::CompositionRoot.signing_secret!)
  end

  it 'creates sorted tenant tuples, serves both routes and withholds raw external identifiers' do
    item = bind_agent
    expect(item.fetch('rebac_tuples')).to eq(["tenant:#{account.id}#role_viewer@group:accounts", "tenant:#{account.id}#role_editor@group:support"])
    expect(response.headers['Cache-Control']).to include('no-store')
    get path("/#{item['id']}"), headers: headers
    expect(response.parsed_body).to include('active' => true, 'version' => 1, 'user_id' => agent.id)
    expect(response.body).not_to include('scim-001', 'subject_digest', 'request_digest')
    expect(changes.sole.payload.dig('data', 'contract')).to eq('contracts.auth.rebac.grpc.v1')
  end

  it 'accepts trusted SAML identities without letting group labels grant administrator access' do
    post path, params: input.merge(provider: 'saml2'), headers: headers, as: :json
    expect(response).to have_http_status(:created)
    expect(membership).to be_agent
    expect(response.parsed_body.fetch('provider')).to eq('saml2')
  end

  it 'replays a duplicate without publishing twice and refuses both changed inputs and duplicate bindings' do
    original = binding_id
    post path, params: input, headers: headers, as: :json
    expect(response.parsed_body).to include('id' => original, 'replayed' => true)
    post path, params: input.merge(external_id: 'different'), headers: headers, as: :json
    expect(response).to have_http_status(:conflict)
    post path, params: input, headers: headers.merge('Idempotency-Key' => 'other'), as: :json
    expect(response).to have_http_status(:conflict)
    expect(changes.count).to eq(1)
  end

  it 'checks versions and preserves signed changes and usage after removing the account membership' do
    change({ finance: 'auditor' })
    expect(response.parsed_body).to include('version' => 2, 'group_mappings' => { 'finance' => 'auditor' })
    remove
    expect(response).to have_http_status(:conflict)
    remove(2)
    expect(response.parsed_body).to include('active' => false, 'rebac_tuples' => [], 'version' => 3)
    expect(changes.count).to eq(3)
    expect(audit.total_usage).to eq(3)
    expect(audit.verify_audit!).to match(/\A[\da-f]{64}\z/)
    change({ finance: 'viewer' }, 3)
    expect(response).to have_http_status(:conflict)
  end

  it 'denies reuse of the old session and cached membership in the removed account only' do
    create(:account_user, user: agent, account: other, role: :agent)
    token = guard.issue_signed_session_token(tenant_id: account.id, actor_id: agent.id, roles: ['agent'])
    auth = { 'Authorization' => "Bearer #{token}" }
    previous = membership
    expect(guard.authenticate(headers: auth, requested_tenant_id: account.id).ok).to be(true)
    remove
    expect(response).to have_http_status(:ok)
    expect(guard.authenticate(headers: auth, requested_tenant_id: account.id).ok).to be(false)
    expect(guard.authorize_member(headers: {}, membership: previous, required_permission: 'read').ok).to be(false)
    expect(other.account_users.find_by!(user: agent)).to be_agent
  end

  it 'protects an agent who was removed and later invited under a new membership' do
    original = binding_id
    perform_enqueued_jobs(only: Agents::DestroyJob) { membership.destroy! }
    replacement = create(:account_user, account: account, user: agent, role: :agent)
    remove
    expect(response).to have_http_status(:conflict)
    expect(replacement.reload).to be_agent
    expect(Chartwebprem::StateRecord.find(original).version).to eq(1)
  end

  it 'rejects IDOR against another account even if the operator is an administrator in both' do
    create(:account_user, account: other, user: admin, role: :administrator)
    outsider = create(:user, account: other, role: :agent)
    get path("/#{binding_id}", other), headers: headers
    expect(response).to have_http_status(:not_found)
    post path, params: input.merge(user_id: outsider.id), headers: headers.merge('Idempotency-Key' => 'foreign'), as: :json
    expect(response).to have_http_status(:not_found)
    get path, headers: agent.create_new_auth_token
    expect(response).to have_http_status(:forbidden)
  end

  it 'rejects unknown fields, invalid issuers, malformed mappings and tuple injection' do
    invalid = [{ provider: 'ldap' }, { issuer: 'https://other.example.test' }, { actor_id: admin.id }, { external_id: '' },
               { group_mappings: { 'bad#group' => 'editor' } }, { group_mappings: { sales: 'owner' } },
               { group_mappings: {} }, { group_mappings: Array.new(101, 'test') }, { user_id: agent.id.to_s }]
    invalid.each do |values|
      post path, params: input.merge(values), headers: headers, as: :json
      expect(response).to have_http_status(:bad_request)
    end
    expect(changes).not_to exist
  end

  it 'retains the membership and original state when publication fails' do
    original = binding_id
    allow(Chartwebprem::UsageLedger).to receive(:create!).and_wrap_original do |write, **args|
      raise ActiveRecord::RecordNotUnique if args[:feature_id] == 'operations.R21-F27.changes'

      write.call(**args)
    end
    remove
    expect(response).to have_http_status(:conflict)
    expect(Chartwebprem::StateRecord.find(original).version).to eq(1)
    expect(membership).to be_agent
    expect(changes.count).to eq(1)
  end

  it 'never applies queued group changes after the binding is revoked' do
    args = { schema_version: 1, group_mappings: { accounts: 'editor' }, expected_version: 1, enqueue: true }
    patch path("/#{binding_id}"), params: args, headers: headers, as: :json
    expect(response).to have_http_status(:accepted)
    receipt = response.parsed_body.fetch('id')
    remove
    Chartwebprem::ScimGroupsJob.perform_now(account.id, receipt)
    expect(Chartwebprem::StateRecord.find(binding_id).payload).to include('active' => false, 'rebac_tuples' => [])
    expect(changes.count).to eq(2)
    expect(account.account_users.where(user: agent)).not_to exist
  end

  it 'replays a durable queued request only once, even after multiple worker executions' do
    args = { schema_version: 1, group_mappings: { staff: 'auditor' }, expected_version: 1, enqueue: true }
    patch path("/#{binding_id}"), params: args, headers: headers, as: :json
    receipt = response.parsed_body.fetch('id')
    patch path("/#{binding_id}"), params: args, headers: headers, as: :json
    expect(response.parsed_body).to include('id' => receipt, 'replayed' => true)
    2.times { Chartwebprem::ScimGroupsJob.perform_now(account.id, receipt) }
    expect(changes.count).to eq(2)
    expect(Chartwebprem::StateRecord.find(binding_id).payload.fetch('group_mappings')).to eq('staff' => 'auditor')
    expect(Chartwebprem::StateRecord.find(receipt).payload['status']).to eq('applied')
  end

  it 'rejects a queued operation when its original administrator has been removed' do
    args = { schema_version: 1, group_mappings: { staff: 'editor' }, expected_version: 1, enqueue: true }
    patch path("/#{binding_id}"), params: args, headers: headers, as: :json
    receipt = response.parsed_body.fetch('id')
    account.account_users.find_by!(user: admin).destroy!
    Chartwebprem::ScimGroupsJob.perform_now(account.id, receipt)
    expect(Chartwebprem::StateRecord.find(binding_id).version).to eq(1)
    expect(changes.count).to eq(1)
  end

  it 'returns a manual fallback and permits inspection when the integration is disabled' do
    original = binding_id
    with_modified_env('CHARTWEBPREM_SCIM_ENABLED' => 'false') do
      change({ staff: 'editor' })
      expect(response).to have_http_status(:service_unavailable)
      expect(response.parsed_body['fallback']).to eq('manual')
      get path("/#{original}"), headers: headers
      expect(response.parsed_body).to include('version' => 1)
    end
  end
end
