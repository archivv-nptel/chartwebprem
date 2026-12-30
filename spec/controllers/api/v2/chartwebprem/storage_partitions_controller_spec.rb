require 'rails_helper'

RSpec.describe 'Storage snapshot API', type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:headers) { admin.create_new_auth_token.merge('Idempotency-Key' => 'capture') }
  let(:data) { { schema_version: 1, retention_days: 7 } }

  around do |example|
    with_modified_env('CHARTWEBPREM_ARCHIVE_KEY' => SecureRandom.hex(32), 'CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32)) { example.run }
  end

  def path(suffix = '', tenant = account, slug = 'storage-partitions')
    "/api/v2/chartwebprem/#{slug}/snapshots#{suffix}?account_id=#{tenant.id}"
  end

  before { Chartwebprem::StorageArchive.new(ActiveRecord::Base.connection).provision(Date.current) }

  after do
    store = Chartwebprem::BackupObject.new(account.id)
    Chartwebprem::StateRecord.where(feature_id: 'operations.R21-F17', tenant_id: account.id).find_each do |item|
      store.delete(item.payload['snapshot'])
    end
  end

  it 'creates an account-bound encrypted snapshot once through both route prefixes' do
    post path('', account, 'postgres-object-store-partitioning-backup'), params: data, headers: headers, as: :json
    expect(response).to have_http_status(:created)
    expect(response.parsed_body['contract_version']).to eq('internal.core.v1')
    expect(response.parsed_body.dig('event', 'type')).to eq(Chartwebprem::Batch4::F17StoragePartitions::EVENT_TYPE)
    post path, params: data, headers: headers, as: :json
    expect(response.parsed_body['replayed']).to be(true)
    post path, params: data.merge(retention_days: 10), headers: headers, as: :json
    expect(response).to have_http_status(:conflict)
    get path, headers: headers
    expect(response.headers['Cache-Control']).to include('no-store')
    expect(response.parsed_body['items'].size).to eq(1)
  end

  it 'denies cross-tenant restores and revoked operators' do
    other = create(:account)
    create(:account_user, account: other, user: admin, role: :administrator)
    post path, params: data, headers: headers, as: :json
    id = response.parsed_body.dig('record', 'id')
    params = { schema_version: 1, expected_version: 1 }
    post path("/#{id}/restore", other), params: params, headers: headers, as: :json
    expect(response).to have_http_status(:not_found)
    post path("/#{id}/restore"), params: params, headers: headers, as: :json
    expect(response.parsed_body.dig('record', 'version')).to eq(2)
    admin.account_users.find_by!(account: account).update!(role: :agent)
    get path("/#{id}"), headers: headers
    expect(response).to have_http_status(:forbidden)
  end

  it 'refuses arbitrary targets, client digests and unavailable Redis' do
    %i[table_name tenant_id object_store_prefix verified].each do |field|
      post path, params: data.merge(field => 'bad'), headers: headers, as: :json
      expect(response).to have_http_status(:bad_request)
    end
    allow(Redis::Alfred).to receive(:with).and_raise(Redis::BaseError)
    post path, params: data, headers: headers, as: :json
    expect(response).to have_http_status(:service_unavailable)
  end

  it 'requires confirmed versions, scopes the audit stream and enforces retention through the API' do
    post path, params: data, headers: headers, as: :json
    id = response.parsed_body.dig('record', 'id')
    get path("/#{id}"), headers: headers
    expect(response.parsed_body['archive_matches']).to be(true)
    get path('/stream'), headers: headers
    expect(response.media_type).to eq('text/event-stream')
    expect(response.body).to include('R21-F17', 'checksum')
    expect(response.body).not_to include('object_sha256')
    params = { schema_version: 1, expected_version: 1 }
    delete path("/#{id}"), params: params, headers: headers, as: :json
    expect(response).to have_http_status(:conflict)
    travel 8.days do
      delete path("/#{id}"), params: params, headers: admin.create_new_auth_token, as: :json
      expect(response).to have_http_status(:no_content)
      ActiveRecord::Base.connection.execute('UPDATE cw_archive.pending_cleanup SET due_at=CURRENT_TIMESTAMP')
      Chartwebprem::ArchiveCleanup.new(ActiveRecord::Base.connection).drain
    end
  end

  it 'keeps the catalog readable during an object store outage and rejects unsafe writes' do
    with_modified_env('CHARTWEBPREM_ARCHIVE_KEY' => nil) do
      post path, params: data, headers: headers, as: :json
      expect(response).to have_http_status(:service_unavailable)
      expect(response.parsed_body).to include('code' => 'CORE_PROVIDER_UNAVAILABLE', 'retryable' => true)
      get path, headers: headers
      expect(response.parsed_body['items']).to eq([])
    end
  end
end
