# Only server-side signals are accepted. Customer data, SQL, request IDs,
# URLs, params, exception messages and model output never enter this queue.
class Chartwebprem::TelemetryCapture
  SERVICE = Chartwebprem::Batch3::F11TelemetrySlo
  CAPACITY = 1000
  def self.accounts
    ENV.fetch('CHARTWEBPREM_R07_ACCOUNTS', '').split(',').map(&:strip).grep(/\A[1-9]\d{0,9}\z/).map(&:to_i).uniq
  end

  def self.events
    Chartwebprem::OutboxEvent.where(feature_id: SERVICE::FEATURE_ID, event_type: SERVICE::EVENT_TYPE)
  end

  def self.usage(row)
    return unless accounts.include?(row.tenant_id)

    new(row.tenant_id).meter(row)
  end

  def initialize(tenant)
    @tenant = tenant
    @queue = "r07:{#{tenant}}:spans"
    @overflow = "#{@queue}:overflow"
  end

  def meter(row)
    raise ArgumentError unless row.tenant_id == @tenant && row.persisted?

    feature = row.feature_id.match?(/\A(?:operations\.)?R21-F[0-9]{2}\z/) ? row.feature_id : 'other'
    operation = %w[create update execute send].include?(row.operation) ? row.operation : 'other'
    payload = { 'kind' => 'usage', 'feature' => feature, 'operation' => operation, 'units' => row.units, 'at' => nanos(row.created_at) }
    self.class.events.create!(id: row.id, tenant_id: @tenant, payload: payload, payload_sha256: checksum(payload, row.id))
  end

  def observe(status:, latency_ms:, cost_usd: 0)
    raise ArgumentError unless %w[ok error].include?(status)
    raise ArgumentError unless [latency_ms, cost_usd].all? { |v| v.is_a?(Numeric) && v.finite? && v >= 0 }

    id = SecureRandom.uuid
    reason = sample(status, latency_ms, cost_usd, id)
    return unless reason

    data = { 'kind' => 'span', 'status' => status, 'latency_ms' => latency_ms.round(3), 'cost_usd' => cost_usd, 'reason' => reason,
             'at' => nanos(Time.current) }
    item = { 'id' => id, 'payload' => data, 'payload_sha256' => checksum(data, id) }
    enqueue(item)
  end

  def stats
    size, overflow = Redis::Alfred.with do |redis|
      redis.multi do |tx|
        tx.llen(@queue)
        tx.get(@overflow)
      end
    end
    counts = self.class.events.where(tenant_id: @tenant).group(:status).count
    { queued: size, overflow: overflow.to_i, delivery: counts }
  end

  def flush
    rows = Redis::Alfred.with { |redis| redis.lrange(@queue, 0, 99) }
    return 0 if rows.empty?

    records = rows.map { |raw| verified(raw) }
    Chartwebprem::OutboxEvent.transaction do
      records.each do |attrs|
        row = self.class.events.find_or_create_by!(id: attrs.fetch('id'), tenant_id: @tenant) { |event| event.assign_attributes(attrs) }
        raise Chartwebprem::RuntimePrimitives::ConflictError unless row.payload_sha256 == attrs.fetch('payload_sha256')
      end
    end
    acknowledge(rows)
    rows.size
  end

  def checksum(data, id)
    Chartwebprem::RuntimePrimitives.hmac_sha256(Chartwebprem::CompositionRoot.signing_secret!, [@tenant, id, data.sort])
  end

  private

  def acknowledge(rows)
    Redis::Alfred.with do |redis|
      redis.watch(@queue) do
        next redis.unwatch unless redis.lindex(@queue, 0) == rows.first

        redis.multi { |tx| tx.ltrim(@queue, rows.size, -1) }
      end
    end
  end

  def nanos(time)
    (time.to_r * 1_000_000_000).to_i.to_s
  end

  def sample(status, latency, cost, id)
    return 'tail_error' if status == 'error'
    return 'tail_high_latency' if latency >= 500
    return 'tail_cost_anomaly' if cost >= 0.05

    depth = Redis::Alfred.with { |redis| redis.llen(@queue) }
    rate = depth >= CAPACITY / 2 ? 0.01 : 0.1
    'head_deterministic' if Digest::SHA256.hexdigest(id)[0, 8].hex < rate * (2**32)
  end

  def offer(json)
    Redis::Alfred.with do |redis|
      8.times do
        result = redis.watch(@queue) do
          if redis.llen(@queue) >= CAPACITY
            redis.multi { |tx| tx.incr(@overflow) } && [0]
          else
            redis.multi { |tx| tx.rpush(@queue, json) }
          end
        end
        return result.first if result
      end
      redis.incr(@overflow)
      0
    end
  end

  def enqueue(item)
    depth = offer(item.to_json)
    return if depth.positive? || item.dig('payload', 'reason') == 'head_deterministic'

    self.class.events.create!(item.merge(tenant_id: @tenant))
  rescue Redis::BaseError, RedisClient::Error, ConnectionPool::TimeoutError
    self.class.events.create!(item.merge(tenant_id: @tenant))
    Rails.logger.warn('r07.telemetry.redis_unavailable')
  end

  def verified(raw)
    item = JSON.parse(raw)
    raise Chartwebprem::RuntimePrimitives::ConflictError unless checksum(item.fetch('payload'), item.fetch('id')) == item.fetch('payload_sha256')

    item.slice('payload', 'id', 'payload_sha256').merge(tenant_id: @tenant, feature_id: SERVICE::FEATURE_ID, event_type: SERVICE::EVENT_TYPE)
  end
end
