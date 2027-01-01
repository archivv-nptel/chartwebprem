# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'LightRAG context', type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:headers) { admin.create_new_auth_token }
  let(:portal) { create(:portal, account: account) }
  let(:seed) { article('Order') }
  let(:middle) { article('Invoice') }
  let(:target) { article('Payment details') }
  let(:endpoint) { 'https://r42.example.test/context' }
  let(:credential) { SecureRandom.hex(32) }
  let(:body) { { schema_version: 1, seed_article_id: seed.id, max_hops: 2 } }

  around do |example|
    with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32), 'CHARTWEBPREM_R42_URL' => endpoint,
                      "CHARTWEBPREM_R42_TOKEN_#{account.id}" => credential) { example.run }
  end

  def article(title)
    create(:article, account: account, author: admin, portal: portal, title: title)
  end

  def path(prefix = 'lightrag-graph')
    "/api/v2/chartwebprem/#{prefix}/context?account_id=#{account.id}"
  end

  def edges
    [{ from: seed.id, to: middle.id, relation: 'cites' }, { from: middle.id, to: target.id, relation: 'related' },
     { from: target.id, to: seed.id, relation: 'follows' }]
  end

  def respond_with(links, tenant = account.id)
    data = { contract: 'contracts.rag.graph.http.v1', tenant_id: tenant, seed_article_id: seed.id, edges: links }
    stub_request(:post, endpoint).with(headers: { 'Authorization' => "Bearer #{credential}" }).to_return(status: 200, body: data.to_json)
  end

  def query(input = body)
    post path('r42-lightrag-multi-hop-context-enrichment'), params: input, headers: headers, as: :json
  end

  it 'reads the current article titles, stops at cycles and cites only allowed paths' do
    respond_with(edges)
    query
    expect(response).to have_http_status(:ok)
    expect(response.headers['Cache-Control']).to include('no-store')
    expect(response.parsed_body.fetch('nodes').pluck('hop')).to eq([1, 2])
    expect(response.parsed_body.fetch('citations').map { |item| item.dig('source', 'title') }).to eq(['Invoice', 'Payment details'])
    get path, headers: headers
    expect(response.parsed_body.fetch('items').pluck('id')).to include(seed.id)
  end

  it 'removes every path through an unpublished intermediate article' do
    respond_with(edges)
    middle.update!(status: :draft)
    query
    expect(response.parsed_body).to include('citations' => [], 'nodes' => [], 'reachable_count' => 0)
    expect(response.body).not_to include('Invoice', 'Payment details')
  end

  it 'rejects foreign seeds and filters foreign endpoints' do
    foreign = create(:article)
    respond_with([{ from: seed.id, to: foreign.id, relation: 'cites' }])
    query
    expect(response.parsed_body.fetch('nodes')).to be_empty
    query(body.merge(seed_article_id: foreign.id))
    expect(response).to have_http_status(:not_found)
    expect(a_request(:post, endpoint)).to have_been_made.once
  end

  it 'never returns unsolicited facts or accepts provider-controlled citations' do
    respond_with([edges.first.merge(title: 'Private information')])
    query
    expect(response).to have_http_status(:service_unavailable)
    expect(response.body).not_to include('Private information')
  end

  it 'limits requests and falls back to local single-hop results after timeout' do
    stub_request(:post, endpoint).to_timeout
    query(body.merge(max_hops: 4))
    expect(response).to have_http_status(:bad_request)
    query
    expect(response.parsed_body).to include('degraded_mode' => true, 'effective_max_hops' => 1, 'citations' => [])
  end
end
