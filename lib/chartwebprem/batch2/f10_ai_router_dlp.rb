class Chartwebprem::Batch2::F10AiRouterDlp
  FEATURE_ID = 'R21-F10'.freeze
  ENTITY_KEY = 'chartwebprem_ai_routing_traces_f10'.freeze
  EVENT_TYPE = 'com.meridian.r21.r38_unified_ai_router_dlp_guardrails.v1'.freeze
  CONTRACT_VERSION = 'contracts.ai.router.openai.v1'.freeze

  ALLOWED_DLP_MODES = %w[redact block].freeze

  include Chartwebprem::RuntimePrimitives
  include Chartwebprem::PromptProtection
  include Chartwebprem::ModelSelection

  def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
    @repo = repo
    @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
    @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
    @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
  end

  def create_route_policy(tenant_id:, actor_id:, idempotency_key: nil, **)
    guard_tenant!(tenant_id)
    payload, latency = Chartwebprem::RuntimePrimitives.measure_ms { build_policy_payload(**) }
    record = @repo.create_state(tenant_id: tenant_id, feature_id: FEATURE_ID, entity_key: ENTITY_KEY,
                                payload: payload, actor_id: actor_id, idempotency_key: idempotency_key)
    build_envelope(record: record, latency_ms: latency, action: 'policy_created')
  end

  def get_route_policy(tenant_id:, id:)
    guard_tenant!(tenant_id)
    record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
    raise Chartwebprem::RuntimePrimitives::NotFoundError unless record && record[:payload]['kind'] == 'route_policy'

    record
  end

  def list_route_policies(tenant_id:, limit: 50)
    guard_tenant!(tenant_id)
    @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit, filter: { kind: 'route_policy' })
  end

  def update_route_policy(tenant_id:, actor_id:, id:, expected_version:, **)
    @repo.check_actor!(tenant_id, actor_id)
    get_route_policy(tenant_id: tenant_id, id: id)
    payload, latency = Chartwebprem::RuntimePrimitives.measure_ms { build_policy_payload(**) }
    record = @repo.update_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id, expected_version: expected_version, payload: payload)
    build_envelope(record: record, latency_ms: latency, action: 'policy_updated')
  end

  def delete_route_policy(tenant_id:, id:)
    guard_tenant!(tenant_id)
    get_route_policy(tenant_id: tenant_id, id: id)
    deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
    raise Chartwebprem::RuntimePrimitives::NotFoundError, "Route policy #{id} not found" unless deleted

    { deleted: true, id: id.to_s, feature_id: FEATURE_ID }
  end

  def route_request(tenant_id:, actor_id:, prompt:, idempotency_key: nil, **)
    guard_tenant!(tenant_id)
    trace_payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
      decision(tenant_id: tenant_id, prompt: prompt, **)
    end
    sanitized = trace_payload.delete('sanitized_prompt')
    trace_payload['dlp_findings'] = trace_payload.fetch('dlp_findings').pluck('type').tally
    if idempotency_key
      trace_payload['request_digest'] = Chartwebprem::RuntimePrimitives.hmac_sha256(Chartwebprem::CompositionRoot.signing_secret!, prompt)
    end
    record = @repo.create_state(
      tenant_id: tenant_id,
      feature_id: FEATURE_ID,
      entity_key: ENTITY_KEY,
      payload: trace_payload,
      actor_id: actor_id,
      idempotency_key: idempotency_key
    )
    response = record.merge(payload: record[:payload].merge('sanitized_prompt' => sanitized, 'router_overhead_ms' => latency_ms))
    build_envelope(record: response, latency_ms: latency_ms, action: 'request_routed')
  end

  def decision(tenant_id:, prompt:, policy_id: nil, **)
    policy = resolve_policy_data(tenant_id: tenant_id, policy_id: policy_id, **)
    mode = policy.delete(:dlp_mode)
    dlp = scan_and_enforce_dlp(text: prompt, dlp_mode: mode)
    degraded = @degraded_registry.degraded?(tenant_id)
    routing = select_route(**policy, degraded: degraded)
    {
      'kind' => 'route_trace', 'contract_version' => CONTRACT_VERSION, 'policy_id' => policy_id,
      'selected_model' => routing[:selected], 'pareto_frontier' => routing[:pareto_frontier], 'eliminated_models' => routing[:eliminated],
      'degraded_mode' => degraded, 'dlp_mode' => mode, 'dlp_findings' => dlp[:findings], 'sanitized_prompt' => dlp[:sanitized_text]
    }
  end

  def total_usage(tenant_id:)
    @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
  end

  private

  def guard_tenant!(tenant_id)
    raise Chartwebprem::RuntimePrimitives::RateLimitError, 'Rate limit exceeded' unless @rate_limiter.allow?(tenant_id)
    raise Chartwebprem::RuntimePrimitives::CircuitOpenError, 'Circuit breaker open' if @circuit_breaker.open?(tenant_id)
  end

  def build_policy_payload(name:, **)
    raise ValidationError unless name.is_a?(String) && name.strip.present?

    policy = normalize_policy(**)
    select_route(**policy.except(:dlp_mode), degraded: false)
    { 'kind' => 'route_policy', 'contract_version' => CONTRACT_VERSION, 'name' => name.strip }.merge(policy.stringify_keys)
  end

  def resolve_policy_data(tenant_id:, policy_id:, **options)
    return normalize_policy(**options) unless policy_id

    raise ValidationError if options.any?

    get_route_policy(tenant_id: tenant_id, id: policy_id)[:payload].symbolize_keys.slice(:candidates, :max_cost_per_1k, :max_latency_ms,
                                                                                         :min_quality, :dlp_mode)
  end

  def normalize_policy(candidates:, max_cost_per_1k: nil, max_latency_ms: nil, min_quality: nil, dlp_mode: 'redact')
    { candidates: normalize_candidates(candidates), max_cost_per_1k: max_cost_per_1k.nil? ? nil : metric(max_cost_per_1k),
      max_latency_ms: max_latency_ms.nil? ? nil : metric(max_latency_ms), min_quality: min_quality.nil? ? nil : metric(min_quality, 1),
      dlp_mode: normalize_dlp_mode(dlp_mode) }
  end

  def normalize_dlp_mode(dlp_mode)
    mode = (dlp_mode || 'redact').to_s.strip.downcase
    return mode if ALLOWED_DLP_MODES.include?(mode)

    raise Chartwebprem::RuntimePrimitives::ValidationError, "Unsupported dlp_mode: #{mode}"
  end

  def build_envelope(record:, latency_ms:, action:)
    data = { action: action, version: record[:version], entity_key: ENTITY_KEY, contract_version: CONTRACT_VERSION }
    event = Chartwebprem::RuntimePrimitives.cloud_event(type: EVENT_TYPE, source: '/api/v2/chartwebprem/ai-router-dlp',
                                                        subject: record[:id], tenant_id: record[:tenant_id], data: data)
    { feature_id: FEATURE_ID, entity_key: ENTITY_KEY, contract_version: CONTRACT_VERSION, record: record, event: event, latency_ms: latency_ms }
  end
end
