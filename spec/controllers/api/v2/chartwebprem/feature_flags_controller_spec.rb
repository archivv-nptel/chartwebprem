require 'rails_helper'

RSpec.describe 'Tenant rollout operations', type: :request do
  let(:account) { create(:account) }
  let(:user) { create(:user, account: account, role: :administrator) }
  let(:headers) { user.create_new_auth_token.merge('Idempotency-Key' => 'first') }
  let(:root) { '/api/v2/chartwebprem/feature-flags/rollouts' }
  let(:path) { "#{root}?account_id=#{account.id}" }
  let(:secret) { SecureRandom.hex(32) }
  let(:expiry) { 1.day.from_now.to_i }
  let(:feature) { Chartwebprem::Batch5::F25FeatureFlags }

  around do |example|
    with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32), 'CHARTWEBPREM_R16_SECRET' => secret) { example.run }
  end

  def rollout(revision = 1)
    values = ['production', 'search', revision, 10_000, 'blue', expiry]
    mac = OpenSSL::HMAC.hexdigest('SHA256', secret, [feature::CONTRACT, account.id, *values].to_json)
    feature::FIELDS.zip(values).to_h.merge('signature' => mac, 'schema_version' => 1)
  end

  def publish(revision = 1, key = 'first')
    post path, headers: headers.merge('Idempotency-Key' => key), params: rollout(revision), as: :json
  end

  it 'persists one signed revision and shares assignments across the alias without exposing the signature' do
    publish
    expect(response).to have_http_status(:created)
    original = response.parsed_body
    expect(original.dig('decision', 'variant')).to eq('blue')
    publish
    expect(response).to have_http_status(:ok)
    get path.sub('feature-flags', 'r16-feature-flags-controlled-rollout-sdk'), headers: headers
    expect(response.parsed_body['items'].sole['decision']).to eq(original['decision'])
    expect(response.body).not_to include('signature')
    expect(response.headers['Cache-Control']).to include('no-store')
  end

  it 'retains emergency disablement across provider failure, retry, restart and a newer revision' do
    publish
    id = response.parsed_body['id']
    with_modified_env('CHARTWEBPREM_R16_SECRET' => nil) do
      publish(2, 'second')
      expect(response).to have_http_status(:service_unavailable)
      post "#{root}/#{id}/disable?account_id=#{account.id}", headers: headers, params: { schema_version: 1, expected_version: 1 }, as: :json
      expect(response.parsed_body.dig('decision', 'reason')).to eq('disabled')
    end
    publish(2, 'second')
    expect(response).to have_http_status(:created)
    publish(2, 'second')
    expect(response).to have_http_status(:ok)
    get "#{root}/#{id}?account_id=#{account.id}", headers: headers
    expect(response.parsed_body.dig('decision', 'variant')).to eq('control')
    publish(1, 'older')
    expect(response).to have_http_status(:conflict)
  end

  it 'denies tampered weights, forged subjects, stale membership and foreign tenants' do
    post path, headers: headers, params: rollout.merge('basis_points' => 7), as: :json
    expect(response).to have_http_status(:bad_request)
    post path, headers: headers, params: rollout.merge('actor' => 99), as: :json
    expect(response).to have_http_status(:bad_request)
    get "#{root}?account_id=#{create(:account).id}", headers: headers
    expect(response).to have_http_status(:unauthorized).or have_http_status(:forbidden)
    user.account_users.find_by!(account: account).update!(role: :agent)
    get path, headers: headers
    expect(response).to have_http_status(:forbidden)
  end
end
