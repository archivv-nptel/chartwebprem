require 'rails_helper'

RSpec.describe Chartwebprem::Batch3::F14HybridSearch do
  let(:rank) { Chartwebprem::SearchRanking.new }

  it 'pins OWN-07 and R21 event versions' do
    expect(described_class::FEATURE_ID).to eq('R21-F14')
    expect(described_class::CONTRACT_VERSION).to eq('contracts.search.hybrid.http.v1')
    expect(described_class::EVENT_TYPE).to eq('com.meridian.r21.r24_hybrid_lexical_vector_search_adapter.v1')
  end

  it 'maps finite vectors to unit-length int8 and preserves zero vectors' do
    expect(rank.quantize_int8([3, -4])).to eq([76, -102])
    expect(rank.quantize_int8([0, 0])).to eq([0, 0])
    expect(rank.quantize_int8([1])).to eq([127])
  end

  it 'rejects missing, nonfinite, oversized and coerced values' do
    [[], [Float::INFINITY], ['1'], Array.new(2049, 0)].each do |vector|
      expect { rank.quantize_int8(vector) }.to raise_error(Chartwebprem::RuntimePrimitives::ValidationError)
    end
  end

  it 'fuses matching IDs once and excludes absent documents' do
    expect(rank.fuse([1, 2], [3, 2])).to eq([2, 1, 3])
    expect(rank.fuse([], [3, 1])).to eq([3, 1])
    expect(rank.fuse([], [])).to be_empty
  end

  it 'scores lexical matches by length and frequency with deterministic ties' do
    documents = { 3 => 'refund', 2 => 'refund', 1 => 'refund and other text', 7 => 'exchange' }
    expect(rank.lexical(documents, 'REFUND')).to eq([2, 3, 1])
    expect(rank.lexical(documents, 'missing')).to be_empty
    expect(rank.lexical({ 3 => '' }, 'empty')).to be_empty
  end
end
