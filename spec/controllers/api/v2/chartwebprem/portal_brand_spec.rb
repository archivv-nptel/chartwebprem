require 'rails_helper'

RSpec.describe 'Portal brand publication', type: :request do
  let(:account) { create(:account) }
  let(:actor) { create(:user, account: account, role: :administrator) }
  let(:host) { 'docs.example.test' }
  let(:portal) { create(:portal, account: account, custom_domain: host, name: 'Native') }
  let(:headers) { actor.create_new_auth_token.merge('Idempotency-Key' => 'branding') }
  let(:input) do
    { schema_version: 1, portal_id: portal.id, locale: 'en', brand_name: 'Public label', domain: host,
      capabilities: %w[render_theme custom_domain], theme: { primary_color: '#004499' } }
  end

  before { account.enable_features!(:help_center) }

  around do |example|
    registry = { host => { account_id: account.id, portal_id: portal.id } }
    with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32), 'CHARTWEBPREM_VERIFIED_PORTALS' => registry.to_json) { example.run }
  end

  def path(suffix = '', slug = 'multi-brand')
    "/api/v2/chartwebprem/#{slug}/brands#{suffix}?account_id=#{account.id}"
  end

  def submit(data = input, auth = headers)
    post path, params: data, headers: auth, as: :json
  end

  def publish
    submit
    id = response.parsed_body.fetch('record').fetch('id')
    %w[init mount render].each_with_index do |hook, index|
      post path("/#{id}/hooks"), params: { schema_version: 1, hook: hook, expected_version: index + 1 }, headers: headers, as: :json
    end
    id
  end

  def visit_portal
    host! host
    get "/hc/#{portal.slug}/en"
  end

  it 'deduplicates retries on the same verified portal locale' do
    submit
    expect(response).to have_http_status(:created)
    submit
    expect(response).to have_http_status(:ok)
    submit(input, headers.merge('Idempotency-Key' => 'race'))
    expect(response).to have_http_status(:conflict)
  end

  it 'refuses spoofed portals, unsupported locales, unverified hosts and cross-account access' do
    [input.merge(portal_id: create(:portal).id), input.merge(locale: 'zz'), input.merge(domain: 'bad.example')].each do |data|
      submit(data)
      expect(response).to have_http_status(:not_found)
    end
    submit(input, create(:user, account: account, role: :agent).create_new_auth_token)
    expect(response).to have_http_status(:forbidden)
  end

  it 'rejects untrusted scripts, malformed manifests and stale hook versions' do
    submit(input.merge(script: 'alert()'))
    expect(response).to have_http_status(:bad_request)
    submit(input.merge(theme: { primary_color: 'red; display:none' }))
    expect(response).to have_http_status(:bad_request)
    id = publish
    post path("/#{id}/hooks"), params: { schema_version: 1, expected_version: 2, hook: 'teardown' }, headers: headers, as: :json
    expect(response).to have_http_status(:conflict)
  end

  it 'streams durable progress and projects the public v2 lens through the long alias' do
    id = publish
    get path("/#{id}/lens/v2", 'multi-brand-help-center-portal'), headers: headers
    expect(response.parsed_body.dig('payload', 'identity', 'brand_name')).to eq('Public label')
    get path('/stream'), headers: headers.merge('Last-Event-ID' => '3')
    expect(response.body).to include('id: 4')
  end

  it 'applies only a published binding and prevents shared page or cookie persistence' do
    publish
    visit_portal
    expect(response).to have_http_status(:ok)
    expect(response.body).to include('Public label', '#004499')
    expect(response.headers['Cache-Control']).to include('no-store')
    expect(response.headers['Set-Cookie']).to be_nil
    expect(portal.reload.name).to eq('Native')
  end

  it 'rejects other slugs and unpublished locales' do
    host! host
    get "/hc/#{create(:portal).slug}/en"
    expect(response).to have_http_status(:not_found)
    get "/hc/#{portal.slug}/zz"
    expect(response).to have_http_status(:not_found)
  end

  it 'invalidates a binding even if the previous host is later restored' do
    publish
    portal.update!(custom_domain: 'new.example.test')
    visit_portal
    expect(response).to have_http_status(:not_found)
    portal.update!(custom_domain: host)
    visit_portal
    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include('Public label')
  end

  it 'fails closed on checksum mismatch' do
    publish
    row = Chartwebprem::StateRecord.find_by!(feature_id: 'operations.R21-F08', tenant_id: account.id)
    row.update!(payload: row.payload.merge('brand_name' => 'Unexpected'))
    visit_portal
    expect(response).to have_http_status(:service_unavailable)
  end
end
