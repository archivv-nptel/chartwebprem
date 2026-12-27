require 'rails_helper'

RSpec.describe Chartwebprem::RuntimePrimitives::TenantRateLimiter do
  let(:tenant) { SecureRandom.uuid }
  let(:key) { "chartwebprem:rate:#{tenant}" }

  let(:pool) { ConnectionPool.new(size: 12, timeout: 2) { Redis.new(Redis::Config.app) } }

  after do
    pool.with { |redis| redis.del(key) }
    pool.shutdown(&:close)
  end

  def concurrent_spend(capacity)
    gate = Concurrent::CyclicBarrier.new(12)
    account = tenant
    Array.new(12) do
      Thread.new do
        limiter = described_class.new(pool: pool, capacity: capacity, refill_per_sec: 0.01)
        raise 'Timed out synchronizing spenders' unless gate.wait(10)

        limiter.allow?(account)
      end
    end.map(&:value)
  end

  it 'admits every simultaneous request within budget' do
    expect(concurrent_spend(12)).to all(be(true))
  end

  it 'allows exactly one request to spend the final token' do
    expect(concurrent_spend(1).count(true)).to eq(1)
  end

  it 'preserves fractional credits and a bounded expiry on the original hash' do
    freeze_time do
      limiter = described_class.new(pool: pool, capacity: 2, refill_per_sec: 0.5)
      pool.with { |redis| redis.hset(key, 'balance', 0.25, 'time', Time.current.to_f) }
      expect(limiter.allow?(tenant, cost: 0.5)).to be(false)
      travel 1.second
      expect(limiter.allow?(tenant, cost: 0.75)).to be(true)
      expect(pool.with { |redis| redis.ttl(key) }).to be_between(3, 4)
      expect(limiter.allow?(tenant, cost: 0.01)).to be(false)
    end
  end

  it 'does not refill twice for a delayed request with an older clock' do
    freeze_time do
      limiter = described_class.new(pool: pool, capacity: 2, refill_per_sec: 1)
      expect(limiter.allow?(tenant)).to be(true)
      travel(-1.second)
      expect(limiter.allow?(tenant)).to be(true)
      travel 1.second
      expect(limiter.allow?(tenant)).to be(false)
    end
  end

  it 'rejects invalid quantities before contacting Redis' do
    [0, -1, nil, Float::INFINITY, Float::NAN, '1'].each do |amount|
      expect { described_class.new(pool: pool, capacity: amount) }.to raise_error(ArgumentError)
      expect { described_class.new(pool: pool, refill_per_sec: amount) }.to raise_error(ArgumentError)
      expect { described_class.new(pool: pool).allow?(tenant, cost: amount) }.to raise_error(ArgumentError)
    end
    expect(pool.with { |redis| redis.exists?(key) }).to be(false)
  end

  it 'raises on corrupt state instead of granting a fresh quota' do
    pool.with { |redis| redis.hset(key, 'balance', 'broken') }
    expect { described_class.new(pool: pool).allow?(tenant) }.to raise_error(Redis::CommandError, /Invalid tenant rate bucket/)
  end
end
