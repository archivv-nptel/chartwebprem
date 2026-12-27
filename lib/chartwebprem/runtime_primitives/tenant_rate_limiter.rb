# frozen_string_literal: true

# Share a bucket across processes. Refuse the request if a competing
# writer wins the WATCH transaction so a token can never be spent twice.
class Chartwebprem::RuntimePrimitives::TenantRateLimiter
  def initialize(capacity: 120, refill_per_sec: 20.0, pool: Redis::Alfred)
    raise ArgumentError unless capacity.positive? && refill_per_sec.positive?

    @pool = pool
    @capacity = capacity.to_f
    @rate = refill_per_sec.to_f
  end

  def allow?(tenant_id, cost: 1.0)
    raise ArgumentError unless cost.positive?

    key = "chartwebprem:rate:#{tenant_id}"
    @pool.with do |redis|
      redis.watch(key) { consume(redis, key, cost) }
    end
  end

  private

  def consume(redis, key, cost)
    balance, updated = redis.hmget(key, 'balance', 'time')
    now = Time.current.to_f
    elapsed = [now - updated.to_f, 0].max
    available = [(balance || @capacity).to_f + (elapsed * @rate), @capacity].min
    if available < cost
      redis.unwatch
      return false
    end

    redis.multi do |transaction|
      transaction.hset(key, 'balance', available - cost, 'time', now)
      transaction.expire(key, (@capacity / @rate).ceil)
    end.present?
  end
end
