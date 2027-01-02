require 'rails_helper'

RSpec.describe Chartwebprem::Batch5::F25FeatureFlags do
  let(:bucket) { Chartwebprem::RolloutBucket }
  let(:flag) do
    { 'environment' => 'staging', 'flag' => 'onboarding', 'expires' => 1500, 'basis_points' => 10_000, 'variant' => 'blue', 'revision' => 7 }
  end

  it 'matches the seed-zero MurmurHash3 x86 reference vectors for empty input, tails and complete words' do
    expect(bucket.hash32('')).to eq(0)
    expect(bucket.hash32('foo')).to eq(0xf6a5_c420)
    expect(bucket.hash32('hello')).to eq(0x248b_fa47)
  end

  it 'retains assignments across rollout changes and gives emergency stop and expiry precedence' do
    result = bucket.evaluate(flag, 42, 70, now: 1000)
    expect(result[:variant]).to eq('blue')
    changed = flag.merge('basis_points' => 0, 'revision' => 8)
    expect(bucket.evaluate(changed, 42, 70, now: 1000)).to include(bucket_bps: result[:bucket_bps], variant: 'control')
    expect(bucket.evaluate(flag, 42, 70, now: 1500)[:reason]).to eq('expired')
    expect(bucket.evaluate(flag, 42, 70, now: 1000, disabled: true)[:variant]).to eq('control')
    expect(bucket.evaluate(flag, 43, 70, now: 1000)[:bucket_bps]).not_to eq(result[:bucket_bps])
  end
end
