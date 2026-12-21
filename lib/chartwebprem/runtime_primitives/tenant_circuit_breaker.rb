# frozen_string_literal: true

# Keep state across Rails workers. A sorted set gives a true rolling window,
# with a TTL so a quiet tenant does not leave permanent keys.
class Chartwebprem::RuntimePrimitives::TenantCircuitBreaker
  def initialize(failure_threshold: 5, window_seconds: 30)
    @threshold = failure_threshold
    @window = window_seconds
  end

  def open?(tenant_id, now: Time.current.to_f)
    Redis::Alfred.with { |redis| redis.zcount(key(tenant_id), "(#{now - @window}", '+inf') } >= @threshold
  end

  def record_failure(tenant_id, now: Time.current.to_f)
    bucket = key(tenant_id)
    Redis::Alfred.with do |redis|
      redis.multi do |transaction|
        transaction.zremrangebyscore(bucket, '-inf', now - @window)
        transaction.zadd(bucket, now, SecureRandom.uuid)
        transaction.zremrangebyrank(bucket, 0, -@threshold - 1)
        transaction.expire(bucket, @window)
      end
    end
  end

  def record_success(tenant_id)
    Redis::Alfred.delete(key(tenant_id))
  end

  private

  def key(tenant_id)
    "chartwebprem:failures:#{tenant_id}"
  end
end
