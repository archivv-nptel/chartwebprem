require 'rails_helper'
require_relative '../../../../support/portal_brand_publication'

RSpec.describe 'Portal brand publication', type: :request do
  include_context 'with verified brand publication'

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

  it 'projects the checked theme in memory and protects verified-host redirects from caching' do
    publish
    brand = Chartwebprem::PortalBrand.lookup(host)
    view = brand.portal
    expect(brand.presentation(view, 'en')['current_hook']).to eq('render')
    expect(view.display_title('en')).to eq('Public label')
    expect(view.color).to eq('#004499')
    expect(view.reload.name).to eq('Native')
    host! host
    get "/hc/#{portal.slug}"
    expect(response).to have_http_status(:redirect)
    expect(response.headers['Cache-Control']).to include('no-store')
    expect(response.headers['Set-Cookie']).to be_nil
  end

  it 'rejects other slugs and unpublished locales' do
    host! host
    get "/hc/#{create(:portal).slug}/en"
    expect(response).to have_http_status(:not_found)
    get "/hc/#{portal.slug}/zz"
    expect(response).to have_http_status(:not_found)
  end

  it 'revokes the binding independently of the HTML renderer when a host is recycled' do
    publish
    brand = Chartwebprem::PortalBrand.lookup(host)
    portal.update!(custom_domain: 'new.example.test')
    visit_portal
    expect(response).to have_http_status(:not_found)
    portal.update!(custom_domain: host)
    expect(brand.presentation(brand.portal, 'en')).to be_nil
  end

  it 'fails closed on checksum mismatch' do
    publish
    row = Chartwebprem::StateRecord.find_by!(feature_id: 'operations.R21-F08', tenant_id: account.id)
    row.update!(payload: row.payload.merge('brand_name' => 'Unexpected'))
    visit_portal
    expect(response).to have_http_status(:service_unavailable)
  end
end
