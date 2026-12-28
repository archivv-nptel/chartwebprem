# frozen_string_literal: true

# A lost WATCH race means the balance changed. Re-read it before deciding
# to return a quota error. A persistently busy store is a dependency error.
class Chartwebprem::RuntimePrimitives::TenantRateLimiter
  MAX_ATTEMPTS = 16

  def initialize(capacity: 120, refill_per_sec: 20.0, pool: Redis::Alfred)
    @pool = pool
    @capacity = positive_amount(capacity)
    @rate = positive_amount(refill_per_sec)
  end

  def allow?(tenant_id, cost: 1.0)
    amount = positive_amount(cost)
    key = "chartwebprem:rate:#{tenant_id}"
    MAX_ATTEMPTS.times do
      result = @pool.with { |redis| redis.watch(key) { consume(redis, key, amount) } }
      return result unless result.nil?
    end
    raise Redis::BaseError, 'Tenant rate budget busy'
  end

  private

  def consume(redis, key, amount)
    balance, updated = redis.hmget(key, 'balance', 'time')
    available, now = refill(balance, updated)
    if available < amount
      redis.unwatch
      return false
    end

    committed = redis.multi do |transaction|
      transaction.hset(key, 'balance', available - amount, 'time', now)
      transaction.expire(key, (@capacity / @rate).ceil)
    end
    true if committed
  end

  def refill(balance, updated)
    now = Time.current.to_f
    return [@capacity, now] if balance.nil? && updated.nil?

    credit = Float(balance, exception: false)
    timestamp = Float(updated, exception: false)
    raise Redis::CommandError, 'Invalid tenant rate bucket' unless credit&.finite? && timestamp&.finite?

    now = [now, timestamp].max
    [[credit + ((now - timestamp) * @rate), @capacity].min, now]
  end

  def positive_amount(value)
    raise ArgumentError unless value.is_a?(Numeric) && value.real? && value.to_f.finite? && value.to_f.positive?

    value.to_f
  end
end
