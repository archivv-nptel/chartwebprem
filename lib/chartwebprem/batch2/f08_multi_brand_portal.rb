class Chartwebprem::Batch2::F08MultiBrandPortal
  FEATURE_ID = 'R21-F08'.freeze
  ENTITY_KEY = 'chartwebprem_core_f08_state_f08'.freeze
  EVENT_TYPE = 'com.meridian.r21.multi_brand_help_center_portal.v1'.freeze
  def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
    @repo = repo
    @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
    @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
    @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
  end

  MANIFEST = Chartwebprem::PortalManifest
  include Chartwebprem::RuntimePrimitives

  def create_portal(tenant_id:, actor_id:, idempotency_key: nil, **)
    guard_tenant!(tenant_id)
    degraded = @degraded_registry.degraded?(tenant_id)
    bundle, latency = Chartwebprem::RuntimePrimitives.measure_ms { MANIFEST.new.build(degraded: degraded, **) }
    record = @repo.create_state(tenant_id: tenant_id, feature_id: FEATURE_ID, entity_key: ENTITY_KEY, payload: bundle,
                                actor_id: actor_id, idempotency_key: idempotency_key)
    envelope(record, 'created', latency)
  end

  def get_portal(tenant_id:, id:, abi_version: nil)
    guard_tenant!(tenant_id)
    row = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
    verify!(row)
    abi_version ? project_abi_lens(row, abi_version: abi_version) : row
  end

  def list_portals(tenant_id:, limit: 50)
    guard_tenant!(tenant_id)
    @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit).each { |row| verify!(row) }
  end

  def update_portal(tenant_id:, actor_id:, id:, expected_version:, **)
    @repo.check_actor!(tenant_id, actor_id)
    get_portal(tenant_id: tenant_id, id: id)
    degraded = @degraded_registry.degraded?(tenant_id)
    bundle, latency = Chartwebprem::RuntimePrimitives.measure_ms { MANIFEST.new.build(degraded: degraded, **) }
    row = @repo.update_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id, expected_version: expected_version, payload: bundle)
    envelope(row, 'updated', latency)
  end

  def delete_portal(tenant_id:, id:, expected_version: nil)
    row = get_portal(tenant_id: tenant_id, id: id)
    @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id, expected_version: expected_version || row[:version])
    { deleted: true, id: id }
  end

  def execute_isolate_hook(tenant_id:, actor_id:, id:, hook:, **options)
    @repo.check_actor!(tenant_id, actor_id)
    record = get_portal(tenant_id: tenant_id, id: id)
    payload, latency = Chartwebprem::RuntimePrimitives.measure_ms do
      MANIFEST.new(record.fetch(:payload)).transition(hook, actor_id, options.fetch(:context, {}), @degraded_registry.degraded?(tenant_id))
    end
    expected = options.fetch(:expected_version, record.fetch(:version))
    row = @repo.update_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id, expected_version: expected,
                             payload: payload)
    envelope(row, "hook_#{hook}", latency).merge(hook: hook, transition: payload['lifecycle_history'].last,
                                                 static_fallback: payload['static_html_shell'])
  end

  def project_abi_lens(record, abi_version:)
    record.merge(abi_version: abi_version, payload: MANIFEST.new(record.fetch(:payload)).project(abi_version))
  end

  def portal_stream(tenant_id:, id:)
    record = get_portal(tenant_id: tenant_id, id: id)
    completed = record[:payload]['lifecycle_history'].pluck('hook')
    MANIFEST::HOOKS.map.with_index do |hook, index|
      data = { hook: hook, status: completed.include?(hook) ? 'completed' : 'pending' }
      Chartwebprem::RuntimePrimitives.format_sse(event: 'portal.lifecycle', data: data, id: "#{id}-#{record[:version]}-#{index}")
    end.join
  end

  def total_usage(tenant_id:)
    @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
  end

  private

  def guard_tenant!(tenant)
    raise RateLimitError unless @rate_limiter.allow?(tenant)
    raise CircuitOpenError if @circuit_breaker.open?(tenant)
  end

  def verify!(row)
    payload = row.fetch(:payload)
    raise ConflictError unless payload['bundle_sha256'] == MANIFEST.digest(payload)
  end

  def envelope(record, action, latency)
    data = record[:payload].slice('degraded_mode', 'bundle_sha256').merge(action: action, version: record[:version], entity_key: ENTITY_KEY)
    event = Chartwebprem::RuntimePrimitives.cloud_event(type: EVENT_TYPE, source: '/api/v2/chartwebprem/multi-brand', subject: record[:id],
                                                        tenant_id: record[:tenant_id], data: data)
    { feature_id: FEATURE_ID, entity_key: ENTITY_KEY, degraded_mode: record[:payload]['degraded_mode'], record: record, event: event,
      latency_ms: latency }
  end
end
