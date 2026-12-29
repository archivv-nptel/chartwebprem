require 'rails_helper'

RSpec.describe 'R24 search checkpoints', type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:headers) { admin.create_new_auth_token.merge('Idempotency-Key' => 'checkpoint') }
  let(:portal) { create(:portal, account: account) }
  let(:article) { create(:article, portal: portal, account: account, title: 'Refund guide') }
  let(:other) { create(:article, portal: portal, account: account, title: 'Exchanges') }
  let(:adapter) { instance_double(Chartwebprem::ContractTransport) }
  let(:query) { { schema_version: 1, query: 'refund', expected_version: 1 } }
  let(:input) { { schema_version: 1, portal_id: portal.id } }

  before do
    account.enable_features!(:help_center)
    article
  end

  around do |example|
    with_modified_env('CHARTWEBPREM_R24_SEARCH_ACCOUNTS' => account.id.to_s, 'CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32),
                      'CHARTWEBPREM_R24_SEARCH_SIGNING_KEY' => SecureRandom.hex(32)) do
      example.run
    end
  end

  def body
    response.parsed_body
  end

  def path(suffix = '', slug = 'hybrid-search')
    "/api/v2/chartwebprem/#{slug}/checkpoints#{suffix}?account_id=#{account.id}"
  end

  def submit(data = input, auth = headers)
    post path, params: data, headers: auth, as: :json
  end

  def checkpoint
    submit
    response.parsed_body.fetch('id')
  end

  def search(id, data = query)
    post path("/#{id}/search", 'r24-hybrid-lexical-vector-search-adapter'), params: data, headers: headers, as: :json
  end

  def enable_search
    Chartwebprem::StateRecord.create!(tenant_id: account.id, feature_id: 'R21-F68', entity_key: "portal.#{portal.id}",
                                      status: 'active', payload: { 'publish' => true }, created_by: admin.id)
    allow(Chartwebprem::ContractTransport).to receive(:new).with('R24_SEARCH', timeout: 0.15).and_return(adapter)
  end

  def rankings
    { 'contract' => 'contracts.search.hybrid.http.v1', 'tenant_id' => account.id.to_s, 'portal_id' => portal.id,
      'bm25' => [article.id], 'ann' => [other.id, article.id] }
  end

  it 'creates one checkpoint without retaining article text and detects changed retries' do
    id = checkpoint
    expect(response.body).not_to include(article.title)
    expect { submit }.not_to change(Chartwebprem::UsageLedger, :count)
    expect(body).to include('id' => id, 'replayed' => true)
    article.update!(content: 'Updated')
    submit
    expect(response).to have_http_status(:conflict)
  end

  it 'isolates pages by the article cursor and rejects invalid boundaries' do
    other
    submit(input.merge(after_id: -1))
    expect(response).to have_http_status(:bad_request)
    submit(input.merge(after_id: article.id))
    expect(body.dig('payload', 'versions').keys).to eq([other.id.to_s])
  end

  it 'does not accept foreign or arbitrary source data' do
    submit(input.merge(portal_id: create(:portal).id))
    expect(response).to have_http_status(:not_found)
    submit(input.merge(documents: [{ id: 1, text: 'untrusted' }]))
    expect(response).to have_http_status(:bad_request)
    submit(input, create(:user, account: account, role: :agent).create_new_auth_token)
    expect(response).to have_http_status(:forbidden)
    search(SecureRandom.uuid)
    expect(response).to have_http_status(:not_found)
  end

  it 'excludes draft, noindex and unpublished locale content from the checkpoint' do
    create(:article, portal: portal, status: :draft)
    create(:article, portal: portal, meta: { noindex: true })
    create(:article, portal: portal, locale: 'fr')
    submit
    expect(body.dig('payload', 'versions').keys).to eq([article.id.to_s])
  end

  it 'uses live lexical retrieval by default with local deep links and no query in the event' do
    search(checkpoint)
    expect(body['mode']).to eq('degraded_bm25_only')
    expect(body['results'].first).to include('title' => 'Refund guide', 'path' => "/hc/#{portal.slug}/articles/#{article.slug}")
    expect(body['event'].to_json).not_to include('refund')
  end

  it 'sends only scoped revisions, quantizes a query and fuses two verified rankings' do
    enable_search
    other
    captured = nil
    allow(adapter).to receive(:post) do |data, _|
      captured = JSON.parse(data)
      rankings
    end
    search(checkpoint, query.merge(query_vector: [1, 0]))
    expect(captured['filter']['article_ids']).to contain_exactly(article.id, other.id)
    expect(captured['vector']).to eq([127, 0])
    expect(body['mode']).to eq('hybrid_rrf')
    expect(body['results'].pluck('id')).to eq([article.id, other.id])
  end

  it 'rechecks withdrawal after the remote call' do
    enable_search
    other
    allow(adapter).to receive(:post) do
      article.update!(status: :draft)
      rankings
    end
    search(checkpoint)
    expect(body['results'].pluck('id')).to eq([other.id])
    expect(response.body).not_to include(article.title)
  end

  it 'rejects foreign candidate IDs and falls back locally on transport failure' do
    enable_search
    other
    id = checkpoint
    allow(adapter).to receive(:post).and_return(rankings.merge('ann' => [999_999]))
    search(id)
    expect(body['mode']).to eq('degraded_bm25_only')
    expect(body['results'].pluck('id')).to eq([article.id])
    allow(adapter).to receive(:post).and_raise(Chartwebprem::ContractTransport::Unavailable)
    search(id)
    expect(body['results'].pluck('id')).to eq([article.id])
  end

  it 'suppresses stale documents until refresh and guards delete and refresh revisions' do
    id = checkpoint
    article.update!(title: 'Corrected refund details')
    search(id)
    expect(body['results']).to be_empty
    data = { schema_version: 1, expected_version: 1 }
    patch path("/#{id}"), params: data, headers: headers, as: :json
    expect(response).to have_http_status(:ok)
    search(id)
    expect(response).to have_http_status(:conflict)
    search(id, query.merge(expected_version: 2))
    expect(body['results'].first['title']).to eq(article.title)
    delete path("/#{id}"), params: data.merge(expected_version: 2), headers: headers, as: :json
    expect(response).to have_http_status(:no_content)
    search(id)
    expect(response).to have_http_status(:not_found)
  end

  it 'checks query limits, empty corpora and portal revocation' do
    id = checkpoint
    search(id, query.merge(top_k: 30))
    expect(response).to have_http_status(:bad_request)
    search(id, query.merge(query: ''))
    expect(response).to have_http_status(:bad_request)
    article.update!(status: :draft)
    submit
    expect(response).to have_http_status(:bad_request)
    portal.update!(archived: true)
    search(id)
    expect(response).to have_http_status(:not_found)
  end
end
