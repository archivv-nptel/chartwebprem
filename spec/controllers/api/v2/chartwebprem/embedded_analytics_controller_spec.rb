require 'rails_helper'

RSpec.describe 'Analytics dashboard operations', type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:headers) { admin.create_new_auth_token.merge('Idempotency-Key' => 'daily') }
  let(:base) { '/api/v2/chartwebprem/embedded-analytics/reports' }
  let(:path) { "#{base}?account_id=#{account.id}" }
  let(:body) { { cadence: 'weekly', schema_version: 1 } }

  around do |example|
    with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32), 'CHARTWEBPREM_R37_PRIVATE_KEY' => nil) { example.run }
  end

  it 'replays one schedule, blocks conflicting requests and removes a versioned schedule' do
    post path, params: body, headers: headers, as: :json
    expect(response).to have_http_status(:created)
    id = response.parsed_body.fetch('id')
    post path, params: body, headers: headers, as: :json
    expect(response).to have_http_status(:ok)
    post path, params: body.merge(cadence: 'daily'), headers: headers, as: :json
    expect(response).to have_http_status(:conflict)
    get path.sub('embedded-analytics', 'r37-embedded-analytics-executive-dashboards'), headers: headers
    expect(response.parsed_body['items'].sole['id']).to eq(id)
    expect(response.headers['Cache-Control']).to include('no-store')
    delete "#{base}/#{id}?account_id=#{account.id}", params: { schema_version: 1, expected_version: 1 }, headers: headers, as: :json
    expect(response).to have_http_status(:no_content)
  end

  it 'keeps the local summary available during an outage and refuses IDOR, revoked roles and injected reports' do
    get path, headers: headers
    proof = response.parsed_body.dig('snapshot', 'proof')
    post "#{base}/embed?account_id=#{account.id}", params: { proof: proof, schema_version: 1 }, headers: headers, as: :json
    expect(response).to have_http_status(:service_unavailable)
    post path, params: body.merge(tenant: 1), headers: headers, as: :json
    expect(response).to have_http_status(:bad_request)
    get "#{base}?account_id=#{create(:account).id}", headers: headers
    expect(response).to have_http_status(:unauthorized).or have_http_status(:forbidden)
    admin.account_users.find_by!(account: account).update!(role: :agent)
    get path, headers: headers
    expect(response).to have_http_status(:forbidden)
  end
end
