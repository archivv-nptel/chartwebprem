class Chartwebprem::Batch3::F11TelemetrySlo
  FEATURE_ID = 'R21-F11'.freeze
  ENTITY_KEY = 'chartwebprem_telemetry_slo_windows_f11'.freeze
  EVENT_TYPE = 'com.meridian.r21.r07_telemetry_error_usage_metering_hook.v1'.freeze
  CONTRACT_VERSION = 'contracts.telemetry.otel.v1'.freeze

  def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
    @repo = repo
    @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
    @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
    @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
  end

  def create_window(tenant_id:, actor_id:, idempotency_key: nil, **)
    guard_tenant!(tenant_id)
    payload, latency = Chartwebprem::RuntimePrimitives.measure_ms { build_window_payload(tenant_id, **) }
    record = @repo.create_state(tenant_id: tenant_id, feature_id: FEATURE_ID, entity_key: ENTITY_KEY, payload: payload,
                                actor_id: actor_id, idempotency_key: idempotency_key)
    build_envelope(record: record, latency_ms: latency, action: 'created')
  end

  def get_window(tenant_id:, id:)
    guard_tenant!(tenant_id)
    record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
    raise Chartwebprem::RuntimePrimitives::NotFoundError, "SLO window #{id} not found" unless record

    record
  end

  def list_windows(tenant_id:, limit: 50)
    guard_tenant!(tenant_id)
    @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
  end

  def update_window(tenant_id:, actor_id:, id:, expected_version:, **)
    @repo.check_actor!(tenant_id, actor_id)
    existing = get_window(tenant_id: tenant_id, id: id)
    attrs = existing[:payload].symbolize_keys.slice(:service_name, :latency_threshold_ms, :cost_threshold_usd, :target_availability)
    payload, latency = Chartwebprem::RuntimePrimitives.measure_ms { build_window_payload(tenant_id, **attrs, **) }
    updated = @repo.update_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id, expected_version: expected_version, payload: payload)
    build_envelope(record: updated, latency_ms: latency, action: 'updated')
  end

  def delete_window(tenant_id:, id:)
    guard_tenant!(tenant_id)
    deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
    raise Chartwebprem::RuntimePrimitives::NotFoundError, "SLO window #{id} not found" unless deleted

    { deleted: true, id: id.to_s, feature_id: FEATURE_ID }
  end

  def total_usage(tenant_id:)
    @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
  end

  private

  def guard_tenant!(tenant_id)
    raise Chartwebprem::RuntimePrimitives::RateLimitError, 'Rate limit exceeded' unless @rate_limiter.allow?(tenant_id)
    raise Chartwebprem::RuntimePrimitives::CircuitOpenError, 'Circuit breaker open' if @circuit_breaker.open?(tenant_id)
  end

  def build_window_payload(tenant, service_name:, traces: [], **)
    settings = thresholds(service_name, **)
    raise ArgumentError unless traces.is_a?(Array) && traces.size <= 1000

    normalized = traces.map { |trace| normalize(trace) }
    raise ArgumentError unless normalized.pluck('trace_id').uniq.size == normalized.size

    degraded = @degraded_registry.degraded?(tenant)
    kept = sample_traces(normalized, settings['head_sample_rate'], settings['latency_threshold_ms'], settings['cost_threshold_usd'], degraded)
    body = settings.merge('contract_version' => CONTRACT_VERSION, 'degraded_mode' => degraded, 'total_traces' => normalized.size,
                          'kept_traces' => kept)
    body.merge!(availability(normalized, settings['target_availability']))
    body.merge('window_sha256' => Chartwebprem::RuntimePrimitives.sha256_hex(body))
  end

  def availability(rows, target)
    rate = rows.empty? ? 0.0 : rows.count { |t| t['status'] == 'error' }.fdiv(rows.size)
    burn = (rate / (1.0 - target)).round(4)
    { 'observed_error_rate' => rate.round(6), 'burn_rate' => burn, 'slo_alert' => burn >= 2.0 }
  end

  def thresholds(service, head_sample_rate: 0.1, latency_threshold_ms: 500.0, cost_threshold_usd: 0.05, target_availability: 0.999)
    raise ArgumentError, 'Invalid service_name' unless identifier?(service)
    raise ArgumentError, 'Invalid head_sample_rate' unless numeric?(head_sample_rate, 1)
    raise ArgumentError unless valid_target?(target_availability)
    raise ArgumentError unless numeric?(latency_threshold_ms) && numeric?(cost_threshold_usd)

    { 'service_name' => service, 'head_sample_rate' => head_sample_rate, 'target_availability' => target_availability,
      'latency_threshold_ms' => latency_threshold_ms, 'cost_threshold_usd' => cost_threshold_usd }
  end

  def valid_target?(target)
    numeric?(target, 1) && target > 0.5 && target < 1
  end

  def normalize(trace)
    raise ArgumentError unless trace.is_a?(Hash)

    row = trace.stringify_keys.sort.to_h
    raise ArgumentError unless row.keys == %w[cost_usd latency_ms status trace_id]
    raise ArgumentError unless identifier?(row['trace_id']) && %w[ok error].include?(row['status'])
    raise ArgumentError unless numeric?(row['latency_ms']) && numeric?(row['cost_usd'])

    row
  end

  def identifier?(value)
    value.is_a?(String) && value.match?(/\A[A-Za-z0-9][A-Za-z0-9_.-]{0,63}\z/)
  end

  def numeric?(value, limit = 86_400_000)
    value.is_a?(Numeric) && value.finite? && value.between?(0, limit)
  end

  def sample_traces(traces, head_rate, lat_thresh, cost_thresh, degraded)
    traces.each_with_object([]) do |trace, kept|
      reason = tail_keep_reason(trace, lat_thresh, cost_thresh)
      if reason
        kept << trace.merge('sampling_reason' => reason)
      elsif !degraded && head_sampled?(trace['trace_id'].to_s, head_rate)
        kept << trace.merge('sampling_reason' => 'head_deterministic')
      end
    end
  end

  def tail_keep_reason(trace, lat_thresh, cost_thresh)
    return 'tail_error' if trace['status'].to_s == 'error'
    return 'tail_high_latency' if trace['latency_ms'].to_f > lat_thresh
    return 'tail_cost_anomaly' if trace['cost_usd'].to_f > cost_thresh

    nil
  end

  def head_sampled?(trace_id, rate)
    return false if rate <= 0.0
    return true if rate >= 1.0

    digest = Chartwebprem::RuntimePrimitives.sha256_hex(trace_id)
    bucket = digest[0, 8].to_i(16).to_f / 0xffffffff
    bucket < rate
  end

  def build_envelope(record:, latency_ms:, action:)
    event = Chartwebprem::RuntimePrimitives.cloud_event(
      type: EVENT_TYPE,
      source: '/api/v2/chartwebprem/telemetry-slo',
      subject: record[:id],
      tenant_id: record[:tenant_id],
      data: { action: action, version: record[:version], entity_key: ENTITY_KEY }
    )
    {
      feature_id: FEATURE_ID,
      entity_key: ENTITY_KEY,
      record: record,
      event: event,
      latency_ms: latency_ms
    }
  end
end
