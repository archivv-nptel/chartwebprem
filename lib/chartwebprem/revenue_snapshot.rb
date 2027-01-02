class Chartwebprem::RevenueSnapshot
  Invalid = Chartwebprem::RuntimePrimitives::ValidationError
  Conflict = Chartwebprem::RuntimePrimitives::ConflictError
  BASE = { 'free' => 240, 'pro' => 60, 'enterprise' => 15 }.freeze

  def initialize(tenant_id, external)
    raise Invalid unless external.is_a?(String) && external.match?(/\A[a-zA-Z0-9_.-]{1,80}\z/)

    @tenant_id = tenant_id
    @external = external
    @rows = Chartwebprem::RevenueSlaPolicy.where(tenant_id: tenant_id, account_external_id: external)
  end

  def publish!(body)
    values = attributes(body)
    latest = head
    return replay(latest, values) if latest && latest.updated_at >= values[:updated_at]

    row = @rows.create!(values)
    Chartwebprem::RefreshRevenueTimersJob.perform_later(@tenant_id, row.id)
    [row, :created]
  end

  def read!(now)
    row = head
    raise Conflict unless row&.updated_at&.between?(now - 5.minutes, now)

    # The authoritative revision is part of the key. Even a delayed cache
    # writer cannot replace a newer tier. Never extend the upstream lifetime.
    key = "cwp:revenue:#{@tenant_id}:#{row.id}:#{row.updated_at.utc.iso8601(6)}"
    value = Redis::Alfred.get(key)
    return JSON.parse(value) if value

    result = terms(row)
    ttl = (row.updated_at + 5.minutes - Time.current).floor
    Redis::Alfred.setex(key, result.to_json, ttl) if ttl.positive?
    result
  end

  private

  def head
    rows = @rows.order(updated_at: :desc, id: :desc).limit(2).lock.to_a
    raise Conflict if rows.size > 1 && rows.first.updated_at == rows.last.updated_at

    rows.first
  end

  def terms(row)
    days = row.days_to_renewal
    raise Invalid unless days.between?(0, 36_600)

    base = BASE.fetch(row.arr_tier) { raise Invalid }
    target = days <= 60 ? [base / 2, 5].max : base
    { 'tier' => row.arr_tier, 'target_minutes' => target, 'renewal_boost' => days <= 60, 'source_at' => row.updated_at.utc.iso8601(6) }
  end

  def replay(row, values)
    unless row.updated_at == values[:updated_at] && row.arr_tier == values[:arr_tier] && row.days_to_renewal == values[:days_to_renewal]
      raise Conflict
    end

    [row, :ok]
  end

  def attributes(body)
    observed = observed_at(body['observed_at'])
    days = body['days_to_renewal']
    raise Invalid unless days.is_a?(Integer) && days.between?(0, 36_600)

    tier = body['arr_tier']
    { updated_at: observed, days_to_renewal: days, arr_tier: tier, target_response_minutes: BASE.fetch(tier) { raise Invalid } }
  end

  def observed_at(text)
    raise Invalid unless text.is_a?(String)

    value = Time.iso8601(text)
    raise Invalid unless value.utc.iso8601(6) == text && value.between?(5.minutes.ago, Time.current)

    value
  rescue ArgumentError
    raise Invalid
  end
end
