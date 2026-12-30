require 'rails_helper'

RSpec.describe Chartwebprem::PublicArticleCache do
  let(:portal) { create(:portal) }
  let(:article) { create(:article, portal: portal, content: '**Public entry**') }
  let(:cache) { described_class.new(article) }

  before { cache.purge }

  it 'coalesces simultaneous misses and returns identical safe HTML through both tiers' do
    expect(cache).to receive(:render).once.and_call_original
    results = Array.new(8) { Thread.new { cache.fetch } }.map(&:value)
    expect(results.count { |result| result.source == 'miss' }).to eq(1)
    expect(results.map(&:html).uniq.size).to eq(1)
    described_class::LOCAL.delete(cache.key)
    restored = cache.fetch
    expect(restored.source).to eq('redis')
    expect(restored.html).to be_html_safe
    expect(restored.html).to include('<strong>Public entry</strong>')
  end

  it 'invalidates on publish, separates tenants and locales and bypasses drafts' do
    key = cache.key
    cache.fetch
    article.update!(content: 'Revision two')
    expect(cache.key).not_to eq(key)
    expect(Redis::Alfred.get(key)).to be_nil
    expect(cache.fetch.html).to include('Revision two')
    old = cache.key
    article.locale = 'es'
    expect(cache.key).not_to eq(old)
    article.reload
    article.account_id += 1
    expect(cache.key).not_to eq(old)
    article.reload
    article.update!(status: :draft)
    expect(cache.fetch.source).to eq('bypass')
  end

  it 'rebuilds an untrusted Redis fragment without ever serving the injected HTML' do
    Redis::Alfred.setex(cache.key, '<script>attack()</script>', 60)
    expect(cache.fetch.html).not_to include('attack()')
    other = described_class.new(create(:article, content: 'Other account'))
    Redis::Alfred.setex(other.key, Redis::Alfred.get(cache.key), 60)
    expect(other.fetch.html).to include('Other account')
  end

  it 'falls back to the renderer on Redis loss and bypasses both caches when disabled' do
    allow(Redis::Alfred).to receive(:get).and_raise(Redis::BaseError)
    allow(Redis::Alfred).to receive(:setex).and_raise(Redis::BaseError)
    expect(cache.fetch.html).to eq(cache.render)
    expect(cache.fetch.source).to eq('memory')
    with_modified_env('CHARTWEBPREM_ARTICLE_CACHE' => 'false') do
      expect(cache.fetch.source).to eq('bypass')
    end
  end
end
