require 'rails_helper'
require_relative '../../../../../support/portal_brand_publication'

RSpec.describe 'Branded help center HTML', type: :request do
  include_context 'with verified brand publication'

  it 'applies only a published binding and prevents shared page or cookie persistence' do
    publish
    visit_portal
    expect(response).to have_http_status(:ok)
    expect(response.body).to include('Public label', '#004499')
    expect(response.headers['Cache-Control']).to include('no-store')
    expect(response.headers['Set-Cookie']).to be_nil
    expect(portal.reload.name).to eq('Native')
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
end
