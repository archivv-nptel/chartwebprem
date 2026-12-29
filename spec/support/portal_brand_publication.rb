RSpec.shared_context 'with verified brand publication' do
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
end
