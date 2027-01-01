require 'rails_helper'

RSpec.describe 'Sealed vault API', type: :request do
  let(:rsa) { OpenSSL::PKey::RSA.generate(2048) }
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:headers) { admin.create_new_auth_token.merge('Idempotency-Key' => 'upload') }
  let(:vault) { SecureRandom.uuid }
  let(:client) { instance_double(Chartwebprem::AuthzedClient) }
  let(:signing) { SecureRandom.hex(36) }
  let(:body) { package(1, 2) }
  let(:id) { upload }
  let(:record) { Chartwebprem::StateRecord.find(id) }
  let(:configuration) do
    { 'CHARTWEBPREM_SIGNING_SECRET' => signing, 'CHARTWEBPREM_AUTHZED_ACCOUNTS' => account.id.to_s,
      'CHARTWEBPREM_R08_SIGNING_PUBLIC_KEY' => rsa.public_key.to_pem }
  end

  around { |example| with_modified_env(configuration) { example.run } }

  before do
    allow(Chartwebprem::AuthzedClient).to receive(:new).and_return(client)
    allow(client).to receive(:check).and_return({ allowed: true, token: 'zed-1' })
  end

  def path(suffix = '', tenant = account, slug = 'e2ee-vault')
    "/api/v2/chartwebprem/#{slug}/secrets#{suffix}?account_id=#{tenant.id}"
  end

  def package(version, epoch)
    bytes = SecureRandom.random_bytes(80)
    claims = { 'iss' => 'R08', 'aud' => 'R21', 'sub' => admin.id.to_s, 'tenant_id' => account.id.to_s, 'epoch' => epoch,
               'purpose' => Chartwebprem::VaultPackage::PURPOSE, 'vault_id' => vault, 'version' => version,
               'sha256' => Digest::SHA256.hexdigest(bytes), 'iat' => Time.current.to_i, 'exp' => 2.minutes.from_now.to_i }
    { schema_version: 1, ciphertext: Base64.strict_encode64(bytes), attestation: JWT.encode(claims, rsa, 'RS256') }
  end

  def upload
    post path('', account, 'r08-zero-knowledge-e2ee-sensitive-vault-mode'), params: body, headers: headers, as: :json
    expect(response).to have_http_status(:created)
    expect(response.parsed_body.dig('event', 'type')).to eq(Chartwebprem::Batch4::F18E2eeVault::EVENT_TYPE)
    response.parsed_body.dig('record', 'id')
  end

  def rotate(data)
    patch path("/#{id}"), params: data.merge(expected_version: 1), headers: headers, as: :json
  end

  it 'separates tenant metadata and replay receipts' do
    expect(id).to be_present
    expect(response.body).not_to include(body[:ciphertext], body[:attestation])
    post path, params: body, headers: headers, as: :json
    expect(response.parsed_body['replayed']).to be(true)
    post path, params: package(1, 2), headers: headers, as: :json
    expect(response).to have_http_status(:conflict)
    expect(Chartwebprem::UsageLedger.where(feature_id: 'operations.R21-F18').count).to eq(1)
  end

  it 'exports only a sealed package with no-store headers and keeps the stream clean' do
    expect(id).to be_present
    get path, headers: headers
    expect(response.parsed_body['items'].first['id']).to eq(id)
    expect(response.body).not_to include(body[:ciphertext], body[:attestation])
    get path("/#{id}"), headers: headers
    expect(response.headers['Cache-Control']).to include('no-store')
    expect(response.parsed_body.dig('package', 'ciphertext')).to eq(body[:ciphertext])
    get path('/stream'), headers: headers
    expect(response.body).not_to include(body[:ciphertext], body[:attestation])
  end

  it 'does not serve stale ciphertext when the epoch advances outside the request query cache' do
    expect(id).to be_present
    membership = account.account_users.find_by!(user_id: admin.id)
    service = Chartwebprem::CompositionRoot.build_vault(account: account, membership: membership)
    Chartwebprem::StateRecord.cache do
      expect(service.get(id)[:version]).to eq(1)
      sql = 'UPDATE chartwebprem_vault_identities SET key_version=key_version+1 WHERE tenant_id=$1 AND vault_id=$2'
      Chartwebprem::VaultIdentity.connection.raw_connection.exec_params(sql, [account.id, vault])
      expect { service.get(id) }.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)
    end
  end

  it 'rejects server plaintext and a caller-provided access list' do
    %i[plaintext allowed_actors tenant_id].each do |field|
      post path, params: body.merge(field => 'denied'), headers: headers, as: :json
      expect(response).to have_http_status(:bad_request)
    end
    expect(Chartwebprem::VaultIdentity.count).to eq(0)
  end

  it 'rejects same-epoch updates, competing rotations and stale deletion' do
    rotate(package(2, 2))
    expect(response).to have_http_status(:conflict)
    winner = package(2, 3)
    rotate(winner)
    expect(response).to have_http_status(:ok)
    rotate(package(2, 4))
    expect(response).to have_http_status(:conflict)
    expect(record.payload['ciphertext']).to eq(winner[:ciphertext])
    delete path("/#{id}"), params: { schema_version: 1, expected_version: 1 }, headers: headers, as: :json
    expect(response).to have_http_status(:conflict)
  end

  it 'keeps an epoch tombstone after removing the package' do
    rotate(package(2, 3))
    delete path("/#{id}"), params: { schema_version: 1, expected_version: 2 }, headers: headers, as: :json
    expect(response).to have_http_status(:no_content)
    expect(Chartwebprem::StateRecord.exists?(id)).to be(false)
    expect(Chartwebprem::VaultIdentity.find_by!(vault_id: vault).key_version).to eq(3)
    post path, params: body, headers: headers.merge('Idempotency-Key' => 'again'), as: :json
    expect(response).to have_http_status(:conflict)
  end

  it 'binds the owner signature to the tenant even when the operator belongs to both' do
    other = create(:account)
    create(:account_user, account: other, user: admin, role: :administrator)
    expect(id).to be_present
    with_modified_env('CHARTWEBPREM_AUTHZED_ACCOUNTS' => other.id.to_s) do
      get path("/#{id}", other), headers: headers
      expect(response).to have_http_status(:not_found)
      post path('', other), params: body, headers: headers, as: :json
      expect(response).to have_http_status(:forbidden)
    end
  end

  it 'rechecks authorization, caches denials only and blocks exports, stream and erase on revocation' do
    expect(id).to be_present
    allow(client).to receive(:check).and_return({ allowed: false, token: 'zed-2' })
    ["/#{id}", '/stream'].each do |suffix|
      get path(suffix), headers: headers
      expect(response).to have_http_status(:forbidden)
    end
    delete path("/#{id}"), params: { schema_version: 1, expected_version: 1 }, headers: headers, as: :json
    expect(response).to have_http_status(:forbidden)
    expect(client).to have_received(:check).exactly(3).times
    expect(record.payload['epoch']).to eq(2)
  end

  it 'rechecks deleted membership before any fresh read or write after a cached denial' do
    membership = account.account_users.find_by!(user_id: admin.id)
    guard = Chartwebprem::VaultGuard.new(account, membership)
    allow(client).to receive(:check).and_return({ allowed: false, token: 'zed-2' })
    expect { guard.authorize!(account, 'read') }.to raise_error(Chartwebprem::RuntimePrimitives::ForbiddenError)
    membership.destroy!
    revision = Chartwebprem::RelationshipGuard.revision_key(account.id)
    Redis::Alfred.setex(revision, 'zed-3', 30)
    allow(client).to receive(:check).and_return({ allowed: true, token: 'zed-4' })
    %w[read write].each do |permission|
      expect { guard.authorize!(account, permission) }.to raise_error(Chartwebprem::RuntimePrimitives::ForbiddenError)
    end
    expect(client).to have_received(:check).once
  ensure
    Redis::Alfred.delete(revision) if revision
  end

  it 'locks the vault without enrollment or on provider failure' do
    with_modified_env('CHARTWEBPREM_AUTHZED_ACCOUNTS' => '') do
      get path, headers: headers
      expect(response).to have_http_status(:service_unavailable)
    end
    allow(client).to receive(:check).and_raise(Chartwebprem::AuthzedClient::Unavailable)
    post path, params: body, headers: headers, as: :json
    expect(response).to have_http_status(:service_unavailable)
    expect(response.parsed_body).to include('code' => 'OWN19_PROVIDER_UNAVAILABLE', 'retryable' => true)
    expect(Chartwebprem::VaultIdentity.count).to eq(0)
  end

  it 'detects damaged ciphertext and never emits it' do
    record.update!(payload: record.payload.merge('ciphertext' => Base64.strict_encode64('x' * 70)))
    get path("/#{id}"), headers: headers
    expect(response).to have_http_status(:conflict)
    expect(response.body).not_to include(record.payload['ciphertext'])
  end

  it 'rolls back key versions on audit failure and reads old signatures after key rollover' do
    expect(id).to be_present
    with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(36)) do
      rotate(package(2, 5))
      expect(response).to have_http_status(:conflict)
      expect(Chartwebprem::VaultIdentity.find_by!(vault_id: vault).key_version).to eq(2)
      with_modified_env('CHARTWEBPREM_RETIRED_AUDIT_KEYS' => [signing].to_json) do
        rotate(package(2, 5))
        expect(response).to have_http_status(:ok)
      end
    end
  end
end
