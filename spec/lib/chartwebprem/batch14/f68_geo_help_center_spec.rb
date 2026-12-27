require 'rails_helper'

RSpec.describe 'Published Help Center exports', type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:portal) { create(:portal, account: account, config: { allowed_locales: %w[en es], draft_locales: ['es'] }) }
  let(:article) { create(:article, account: account, portal: portal, title: 'Returns', content: 'Review within a week.') }
  let(:path) { "/hc/#{portal.slug}/llms.txt" }
  let(:markdown) { "/hc/#{portal.slug}/articles/#{article.slug}.md" }
  let(:setting) do
    Chartwebprem::StateRecord.create!(tenant_id: account.id, feature_id: 'R21-F68', entity_key: "portal.#{portal.id}",
                                      created_by: admin.id, payload: { publish: true })
  end

  around do |example|
    with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32), 'HELPCENTER_URL' => 'http://www.example.com') { example.run }
  end

  it 'requires explicit opt-in, uses a verified root and withdraws immediately' do
    article
    get path
    expect(response).to have_http_status(:not_found)
    setting
    get path
    expect(response.body).to include("[Returns](http://www.example.com#{markdown})")
    expect(response.headers['Cache-Control']).to include('no-store')
    get markdown
    expect(response.body).to eq(article.content)
    article.update!(status: :draft)
    get path
    expect(response.body).not_to include('Returns')
    get markdown
    expect(response).to have_http_status(:not_found)
  end

  it 'never uses an HTML preview token as permission to export a draft' do
    article.update!(status: :draft)
    get markdown, params: { preview_token: article.preview_token }
    expect(response).to have_http_status(:not_found)
    expect(response.body).to be_empty
    expect(response.headers['Cache-Control']).to include('no-store')
  end

  it 'returns the same empty response for a missing article and a different portal' do
    other = create(:portal)
    ["/hc/#{portal.slug}/articles/no-such-slug.md", "/hc/#{other.slug}/articles/#{article.slug}.md"].each do |url|
      get url
      expect(response).to have_http_status(:not_found)
      expect(response.body).to be_empty
      expect(response.headers['X-Content-Type-Options']).to eq('nosniff')
    end
  end

  it 'excludes noindex entries from the manifest and raw Markdown' do
    setting
    article.update!(meta: { noindex: true })
    get path
    expect(response.body).not_to include('Returns')
    get markdown
    expect(response).to have_http_status(:not_found)
  end

  it 'excludes hidden locales, draft articles and unrelated portals' do
    setting
    create(:article, account: account, portal: portal, title: 'Hidden', locale: 'es')
    create(:article, account: account, portal: portal, title: 'Draft', status: :draft)
    create(:article, title: 'Other')
    get path
    expect(response).to have_http_status(:ok)
    %w[Hidden Draft Other].each { |title| expect(response.body).not_to include(title) }
  end

  it 'never exposes a mislinked cross-account article through either representation' do
    setting
    mismatch = create(:article, portal: portal, title: 'Confidential')
    # Simulate a legacy import that bypassed Article#ensure_account_id.
    mismatch.account = create(:account)
    mismatch.save!(validate: false)
    expect(mismatch.reload.account_id).not_to eq(portal.account_id)
    get path
    expect(response.body).not_to include('Confidential')
    get "/hc/#{portal.slug}/articles/#{mismatch.slug}.md"
    expect(response).to have_http_status(:not_found)
  end

  it 'blocks invalid pages and suspended publication' do
    setting
    get "#{path}?page=0"
    expect(response).to have_http_status(:bad_request)
    setting.update!(status: :degraded)
    get path
    expect(response).to have_http_status(:not_found)
  end

  it 'allows only administrators to preview the canonical export and its digest' do
    article
    url = "/api/v2/chartwebprem/geo-help-center/portals/#{portal.slug}/manifest?account_id=#{account.id}"
    get url
    expect(response).to have_http_status(:unauthorized)
    get url, headers: admin.create_new_auth_token
    expect(response).to have_http_status(:ok)
    data = response.parsed_body
    expect(data['public_export']).to be(false)
    expect(data['sha256']).to eq(Digest::SHA256.hexdigest(data['manifest']))
  end
end
