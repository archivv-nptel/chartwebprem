# frozen_string_literal: true

# R21-F04: SLA Timers & Escalation Routing service.
# Hybrid heuristic + R38 routed structured-output escalation engine with calibrated
# confidence scoring, verifiable source-span grounding, SLA timer evaluation,
# per-tenant resilience controls, CloudEvents 1.0 envelopes, and DB-backed state.
class Chartwebprem::Batch1::F04SlaRouting
  include Chartwebprem::Batch1::SlaPolicyInput
  include Chartwebprem::Batch1::SlaTimers
  include Chartwebprem::Batch1::SlaInference

  RuntimePrimitives = Chartwebprem::RuntimePrimitives
  FEATURE_ID = 'R21-F04'
  ENTITY_KEY = 'chartwebprem_core_f04_state_f04'
  EVENT_TYPE = 'com.meridian.r21.sla_timers_escalation_routing.v1'
  EVENT_SOURCE = '/chartwebprem/r21/f04-sla-routing'
  SLA_P95_MS = 950.0
  FALLBACK_SLA_MS = 35.0

  VALID_PRIORITIES = %w[low medium high critical].freeze
  ESCALATION_TIERS = %w[L1 L2 L3 EXECUTIVE].freeze
  DEFAULT_ROUTING_TARGETS = {
    'L1' => 'support-tier-1',
    'L2' => 'support-tier-2',
    'L3' => 'engineering-oncall',
    'EXECUTIVE' => 'executive-escalation'
  }.freeze

  TIER_KEYWORDS = {
    'EXECUTIVE' => %w[executive ceo legal lawsuit regulator compliance breach outage].freeze,
    'L3' => %w[critical security p0 p1 production down outage data-loss].freeze,
    'L2' => %w[urgent escalation timeout degraded blocked refund sla].freeze,
    'L1' => %w[warning delayed follow-up question status].freeze
  }.freeze

  def initialize(repository:, primary_evaluator: nil, circuit_breaker: nil, rate_limiter: nil, **options)
    @repo = repository
    @primary_evaluator = primary_evaluator
    @circuit_breaker = circuit_breaker || RuntimePrimitives::TenantCircuitBreaker.new
    @rate_limiter = rate_limiter || RuntimePrimitives::TenantRateLimiter.new
    @degraded_registry = options[:degraded_registry] || RuntimePrimitives::TenantDegradedRegistry.new
  end

  def create_policy(tenant_id:, actor_id:, params:, idempotency_key: nil)
    enforce_rate_limit!(tenant_id)
    payload = build_policy_payload(params)
    record = @repo.create_state(
      tenant_id: tenant_id, feature_id: FEATURE_ID, entity_key: ENTITY_KEY,
      payload: payload, actor_id: actor_id, idempotency_key: idempotency_key
    )
    attach_event(record, tenant_id, 'policy.created')
  end

  def get_policy(tenant_id:, id:)
    record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
    raise RuntimePrimitives::NotFoundError, "SLA policy #{id} not found" unless record && policy_record?(record)

    record
  end

  def list_policies(tenant_id:, limit: 50)
    @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit, filter: { record_type: 'sla_policy' })
         .select { |rec| policy_record?(rec) }
  end

  def update_policy(tenant_id:, actor_id:, id:, expected_version:, params:)
    enforce_rate_limit!(tenant_id)
    @repo.check_actor!(tenant_id, actor_id)
    current = get_policy(tenant_id: tenant_id, id: id)
    merged = build_policy_payload(current[:payload].merge(stringify_keys(params)))
    updated = @repo.update_state(
      tenant_id: tenant_id, feature_id: FEATURE_ID, id: id,
      expected_version: expected_version, payload: merged
    )
    attach_event(updated, tenant_id, 'policy.updated')
  end

  def delete_policy(tenant_id:, actor_id:, id:)
    enforce_rate_limit!(tenant_id)
    @repo.check_actor!(tenant_id, actor_id)
    get_policy(tenant_id: tenant_id, id: id)
    @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
    { deleted: true, id: id.to_s, usage_refunded: false }
  end

  def evaluate_escalation(tenant_id:, actor_id:, params:, idempotency_key: nil, &)
    enforce_rate_limit!(tenant_id)
    @repo.check_actor!(tenant_id, actor_id)
    fingerprint = RuntimePrimitives.sha256_hex(stringify_keys(params).sort)
    previous = @repo.replay_for(idempotency_key, fingerprint)
    return attach_event(previous, tenant_id, 'escalation.evaluated') if previous

    payload = evaluate(tenant_id, params).merge('request_digest' => fingerprint)
    payload.merge!(params.slice(:conversation_id, :policy_revision).stringify_keys)
    record = save_decision(tenant_id, actor_id, idempotency_key, payload, &)
    attach_event(record, tenant_id, 'escalation.evaluated')
  end

  def set_degraded_mode(tenant_id:, enabled:)
    @degraded_registry.set(tenant_id, enabled)
    { tenant_id: tenant_id.to_s, degraded: @degraded_registry.degraded?(tenant_id) }
  end

  def degraded_mode?(tenant_id:)
    @degraded_registry.degraded?(tenant_id)
  end

  def total_usage(tenant_id:)
    @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
  end

  private

  def evaluate(tenant_id, params)
    input = validate_evaluation_input(tenant_id, params)
    times = [input[:first_responded_at], input[:resolved_at]].compact
    raise RuntimePrimitives::ValidationError if input[:evaluated_at] < input[:created_at]
    raise RuntimePrimitives::ValidationError unless times.all? { |t| t.between?(input[:created_at], input[:evaluated_at]) }

    timers = compute_timers(input)
    decision, latency = RuntimePrimitives.measure_ms { run_hybrid_engine(tenant_id, input, timers) }
    build_evaluation_payload(input, timers, decision, latency)
  end

  def save_decision(tenant, actor, key, payload)
    Chartwebprem::StateRecord.transaction do
      yield if block_given?
      record = @repo.create_state(tenant_id: tenant, feature_id: FEATURE_ID, entity_key: ENTITY_KEY,
                                  payload: payload, actor_id: actor, idempotency_key: key)
      Chartwebprem::SlaCallback.record!(tenant, record) unless record[:replayed]
      record
    end
  rescue RuntimePrimitives::ConflictError
    @repo.replay_for(key, payload.fetch('request_digest')) || raise
  end

  def policy_record?(record)
    payload = record[:payload]
    payload.is_a?(Hash) && payload['record_type'] == 'sla_policy'
  end

  def enforce_rate_limit!(tenant_id)
    return if @rate_limiter.allow?(tenant_id)

    raise RuntimePrimitives::RateLimitError, "Rate limit exceeded for tenant #{tenant_id}"
  end

  def build_evaluation_payload(input, timers, decision, latency_ms)
    {
      'record_type' => 'sla_evaluation',
      'policy_id' => input[:policy_id],
      'timers' => timers,
      'breach_state' => timers['breach_state'],
      'escalation_tier' => decision[:escalation_tier],
      'routing_target' => decision[:routing_target],
      'confidence' => decision[:confidence],
      'source_spans' => decision[:source_spans],
      'engine_mode' => decision[:engine_mode],
      'fallback_used' => decision[:fallback_used],
      'evaluation_latency_ms' => latency_ms,
      'sla_target_ms' => decision[:fallback_used] ? FALLBACK_SLA_MS : SLA_P95_MS
    }
  end

  def attach_event(record, tenant_id, action)
    event = RuntimePrimitives.cloud_event(
      type: EVENT_TYPE, source: EVENT_SOURCE, subject: "#{action}:#{record[:id]}",
      tenant_id: tenant_id, data: { id: record[:id], action: action, payload: record[:payload] }
    )
    record.merge(event: event)
  end

  def clamp_confidence(value)
    value.to_f.clamp(0.0, 1.0).round(4)
  end

  def stringify_keys(hash)
    return {} unless hash.is_a?(Hash)

    hash.transform_keys(&:to_s)
  end
end
