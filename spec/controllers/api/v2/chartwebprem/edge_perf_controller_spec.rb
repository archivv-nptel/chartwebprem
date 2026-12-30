require 'rails_helper'

RSpec.describe 'Edge performance operations', type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:portal) { create(:portal, account: account, custom_domain: 'www.example.com') }
  let!(:article) { create(:article, portal: portal, author: admin, content: "# Welcome\n\n#{'Some **public** content. ' * 80}") }
  let(:headers) { admin.create_new_auth_token.merge('Idempotency-Key' => 'first') }
  let(:base) { '/api/v2/chartwebprem/edge-perf/benchmarks' }
  let(:path) { "#{base}?account_id=#{account.id}" }
  let(:public_path) { "/hc/#{portal.slug}/articles/#{article.slug}" }
  let(:body) { { schema_version: 1, article_id: article.id, version: Chartwebprem::PublicArticleCache.new(article).version } }

  around do |example|
    with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32), 'HELPCENTER_URL' => ENV.fetch('FRONTEND_URL', nil)) { example.run }
  end

  it 'warms a real published URL, bypasses credentials and denies a different tenant at the same path' do
    host! portal.custom_domain
    get public_path
    expect(response).to have_http_status(:ok)
    expect(response.headers['X-Article-Cache']).to eq('miss')
    get public_path
    expect(response.headers['X-Article-Cache']).to eq('memory')
    expect(response.headers['Cache-Control']).to include('no-store')
    create(:portal, custom_domain: 'second.example.com')
    host! 'second.example.com'
    get public_path
    expect(response).to have_http_status(:not_found)
    expect(response.body).not_to include('Some <strong>public</strong>')
  end

  it 'bypasses credentials, previews and stream headers' do
    host! portal.custom_domain
    get public_path, headers: { 'Authorization' => 'Bearer test' }
    expect(response.headers['X-Article-Cache']).to eq('bypass')
    get "#{public_path}?preview_token=invalid"
    expect(response.headers['X-Article-Cache']).to eq('bypass')
    get public_path, headers: { 'Last-Event-ID' => '1' }
    expect(response.headers['X-Article-Cache']).to eq('bypass')
  end

  it 'measures actual renders and hits and replays a single signed receipt through both aliases' do
    get "/api/v2/chartwebprem/edge-caching-streaming-latency-optimization/benchmarks?account_id=#{account.id}", headers: headers
    expect(response.parsed_body['articles'].sole['id']).to eq(article.id)
    expect(response.headers['Cache-Control']).to include('no-store')
    post path, params: body, headers: headers, as: :json
    expect(response).to have_http_status(:created)
    row = response.parsed_body
    stats = row.fetch('payload')
    expect(stats['p95_baseline_us']).to eq(stats['baseline_us'].sort[18])
    expect(stats['p95_cached_us']).to eq(stats['cached_us'].sort[18])
    expect(stats['met_target']).to eq(stats['p95_cached_us'] <= 0.6 * stats['p95_baseline_us'])
  end

  it 'replays exactly one result, with one event in the authenticated stream' do
    post path, params: body, headers: headers, as: :json
    row = response.parsed_body
    stats = row.fetch('payload')
    post path, params: body, headers: headers, as: :json
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.fetch('id')).to eq(row.fetch('id'))
    get "#{base}/#{row['id']}?account_id=#{account.id}", headers: headers
    expect(response.parsed_body['payload']).to eq(stats)
    get "#{base}/stream?account_id=#{account.id}", headers: headers
    expect(response.media_type).to eq('text/event-stream')
    expect(response.body.scan('benchmark.created').length).to eq(1)
    expect(response.body).to include('com.meridian.r21.edge_caching_streaming_latency_optimization.v1')
    expect(response.body).not_to include(article.content)
  end

  it 'denies foreign articles, revoked members, unpublished revisions and supplied latency figures' do
    other = create(:article)
    post path, params: body.merge(article_id: other.id), headers: headers, as: :json
    expect(response).to have_http_status(:not_found)
    post path, params: body.merge(baseline_samples_ms: [900]), headers: headers, as: :json
    expect(response).to have_http_status(:bad_request)
    post path, params: body.merge(article_id: 'invalid'), headers: headers, as: :json
    expect(response).to have_http_status(:bad_request)
    article.update!(content: 'Changed')
    post path, params: body, headers: headers, as: :json
    expect(response).to have_http_status(:conflict)
    article.update!(status: :draft)
    post path, params: body, headers: headers, as: :json
    expect(response).to have_http_status(:not_found)
    admin.account_users.find_by!(account: account).update!(role: :agent)
    get path, headers: headers
    expect(response).to have_http_status(:forbidden)
  end

  it 'rolls back an interrupted write, blocks during degradation and allows a safe retry' do
    registry = Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
    registry.set(account.id, true)
    post path, params: body, headers: headers, as: :json
    expect(response).to have_http_status(:service_unavailable)
    registry.set(account.id, false)
    Account.transaction(requires_new: true) do
      post path, params: body, headers: headers, as: :json
      expect(response).to have_http_status(:created)
      raise ActiveRecord::Rollback
    end
    expect(Chartwebprem::StateRecord.where(tenant_id: account.id)).to be_empty
    post path, params: body, headers: headers, as: :json
    expect(response).to have_http_status(:created)
  ensure
    registry.set(account.id, false)
  end
end
