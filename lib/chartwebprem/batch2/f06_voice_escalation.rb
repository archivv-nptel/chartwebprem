# frozen_string_literal: true

class Chartwebprem::Batch2::F06VoiceEscalation
  FEATURE_ID = 'R21-F06'
  ENTITY_KEY = 'chartwebprem_core_f06_state_f06'
  EVENT_TYPE = 'com.meridian.r21.r27_live_voice_screen_share_escalation.v1'
  ALLOWED_MODES = %w[voice screen_share voice_and_screen].freeze
  RRF_K = 60.0

  def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
    @repo = repo
    @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
    @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
    @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
  end

  def create_session(tenant_id:, actor_id:, mode:, conversation_id:, **routing)
    candidates = routing.fetch(:candidates, [])
    allowed_bitmap = routing[:allowed_bitmap]
    idempotency_key = routing[:idempotency_key]
    guard_tenant!(tenant_id)
    plan, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
      build_escalation_plan(tenant_id: tenant_id, mode: mode, conversation_id: conversation_id,
                            candidates: candidates, allowed_bitmap: allowed_bitmap)
    end

    plan.merge!(routing.fetch(:binding, {}))
    plan['audit_checksum'] = checksum(plan)
    record = @repo.create_state(
      tenant_id: tenant_id,
      feature_id: FEATURE_ID,
      entity_key: ENTITY_KEY,
      payload: plan,
      actor_id: actor_id,
      idempotency_key: idempotency_key
    )
    build_envelope(record: record, latency_ms: latency_ms, action: 'created')
  end

  def transition(record, expected, changes)
    payload = record.fetch(:payload).merge(changes)
    payload['audit_checksum'] = checksum(payload)
    @repo.update_state(tenant_id: record.fetch(:tenant_id), feature_id: FEATURE_ID, id: record.fetch(:id),
                       expected_version: expected, payload: payload)
  end

  def get_session(tenant_id:, id:)
    guard_tenant!(tenant_id)
    record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
    raise Chartwebprem::RuntimePrimitives::NotFoundError, "Escalation session #{id} not found" unless record

    raise Chartwebprem::RuntimePrimitives::NotFoundError unless record[:entity_key] == ENTITY_KEY
    raise Chartwebprem::RuntimePrimitives::ConflictError unless record[:payload]['audit_checksum'] == checksum(record[:payload])

    record
  end

  def list_sessions(tenant_id:, limit: 50)
    guard_tenant!(tenant_id)
    @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
  end

  def update_session(tenant_id:, actor_id:, id:, expected_version:, **options)
    @repo.check_actor!(tenant_id, actor_id)
    mode = options.fetch(:mode)
    candidates = options.fetch(:candidates, [])
    allowed_bitmap = options[:allowed_bitmap]
    status = options.fetch(:status, 'active')
    guard_tenant!(tenant_id)
    existing = get_session(tenant_id: tenant_id, id: id)
    plan, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
      build_escalation_plan(tenant_id: tenant_id, mode: mode, conversation_id: existing[:payload]['conversation_id'],
                            candidates: candidates, allowed_bitmap: allowed_bitmap)
    end

    updated = @repo.update_state(
      tenant_id: tenant_id, feature_id: FEATURE_ID, id: id,
      expected_version: expected_version, payload: plan, status: status
    )
    build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
  end

  def delete_session(tenant_id:, id:)
    guard_tenant!(tenant_id)
    deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
    raise Chartwebprem::RuntimePrimitives::NotFoundError, "Escalation session #{id} not found" unless deleted

    { deleted: true, id: id.to_s, feature_id: FEATURE_ID }
  end

  def progress_stream(tenant_id:, id:)
    record = get_session(tenant_id: tenant_id, id: id)
    stages = [record[:payload].fetch('planner'), record[:payload].fetch('phase')]
    stages.each_with_index.map do |stage, idx|
      Chartwebprem::RuntimePrimitives.format_sse(
        event: 'voice_escalation.progress',
        id: "#{record[:id]}-#{idx}",
        data: { session_id: record[:id], stage: stage, step: idx + 1, total: stages.length }
      )
    end.join
  end

  def total_usage(tenant_id:)
    @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
  end

  private

  def guard_tenant!(tenant_id)
    raise Chartwebprem::RuntimePrimitives::RateLimitError, 'Rate limit exceeded' unless @rate_limiter.allow?(tenant_id)
    raise Chartwebprem::RuntimePrimitives::CircuitOpenError, 'Circuit breaker open' if @circuit_breaker.open?(tenant_id)
  end

  def build_escalation_plan(tenant_id:, mode:, conversation_id:, candidates:, allowed_bitmap:)
    clean_mode = mode.to_s.strip
    raise ArgumentError, "Unsupported escalation mode: #{clean_mode}" unless ALLOWED_MODES.include?(clean_mode)
    raise ArgumentError, 'conversation_id is required' if conversation_id.to_s.strip.empty?

    degraded = @degraded_registry.degraded?(tenant_id)
    ranked = degraded ? fallback_candidates(candidates, allowed_bitmap) : fuse_candidates(candidates, allowed_bitmap)
    body = {
      'phase' => 'awaiting_consent',
      'mode' => clean_mode,
      'conversation_id' => conversation_id.to_s,
      'degraded_mode' => degraded,
      'planner' => degraded ? 'deterministic_fallback' : 'cost_based_rrf_bitmap',
      'ranked_agents' => ranked
    }
    body['audit_checksum'] = checksum(body)
    body
  end

  def checksum(body)
    data = body.except('audit_checksum').merge('ranked_agents' => body.fetch('ranked_agents').map { |agent| agent.sort.to_h })
    Chartwebprem::RuntimePrimitives.sha256_hex(data.sort)
  end

  def fuse_candidates(candidates, allowed_bitmap)
    filtered = apply_predicate_and_bitmap(candidates, allowed_bitmap)
    scores = reciprocal_ranks(filtered)
    ranked = filtered.map { |c| c.merge('rrf_score' => scores[c['agent_id']].round(6)) }
    ranked.sort_by { |c| [-c['rrf_score'], c['agent_id']] }
  end

  def reciprocal_ranks(filtered)
    by_latency = filtered.sort_by { |c| [c['latency_ms'] || Float::INFINITY, c['agent_id']] }
    by_quality = filtered.sort_by { |c| [-c['quality_score'].to_f, c['agent_id']] }

    scores = Hash.new(0.0)
    by_latency.each_with_index { |c, idx| scores[c['agent_id']] += 1.0 / (RRF_K + idx + 1) }
    by_quality.each_with_index { |c, idx| scores[c['agent_id']] += 1.0 / (RRF_K + idx + 1) }

    scores
  end

  def fallback_candidates(candidates, allowed_bitmap)
    apply_predicate_and_bitmap(candidates, allowed_bitmap)
      .sort_by { |c| [c['latency_ms'] || Float::INFINITY, c['agent_id']] }
      .map { |c| c.merge('rrf_score' => 0.0, 'fallback' => true) }
  end

  def apply_predicate_and_bitmap(candidates, allowed_bitmap)
    raise Chartwebprem::RuntimePrimitives::ValidationError if Array(candidates).size > Chartwebprem::VoiceCandidates::MAX

    list = Array(candidates).map { |c| c.transform_keys(&:to_s) }
    # Predicate pushdown: drop offline or overloaded agents before ranking
    pushed = list.select { |c| c.fetch('online', true) && c.fetch('active_calls', 0).to_i < 5 }
    return pushed if allowed_bitmap.nil?

    intersect(pushed, allowed_bitmap)
  end

  def intersect(pushed, allowed_bitmap)
    ids = pushed.pluck('agent_id').map(&:to_s)
    positions = ids.each_with_index.to_h
    grants = Array(allowed_bitmap).filter_map { |id| positions[id.to_s] }
    mask = grants.reduce(0) { |bits, index| bits | (1 << index) }
    pushed.select.with_index { |_agent, index| mask[index] == 1 }
  end

  def build_envelope(record:, latency_ms:, action:)
    event = Chartwebprem::RuntimePrimitives.cloud_event(
      type: EVENT_TYPE,
      source: '/api/v2/chartwebprem/voice-escalation',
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
