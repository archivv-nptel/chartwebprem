# frozen_string_literal: true

require 'time'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch1
    # R21-F04: SLA Timers & Escalation Routing service.
    # Hybrid heuristic + R38 routed structured-output escalation engine with calibrated
    # confidence scoring, verifiable source-span grounding, SLA timer evaluation,
    # per-tenant resilience controls, CloudEvents 1.0 envelopes, and DB-backed state.
    class F04SlaRouting
      FEATURE_ID = 'r21-f04'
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

      def initialize(repository:, signing_secret_provider: nil, primary_evaluator: nil,
                     circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repository
        @signing_secret_provider = signing_secret_provider || -> { ENV['CHARTWEBPREM_SIGNING_SECRET'].to_s }
        @primary_evaluator = primary_evaluator
        @circuit_breaker = circuit_breaker || RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_policy(tenant_id:, actor_id:, params:, idempotency_key: nil)
        enforce_rate_limit!(tenant_id)
        payload = build_policy_payload(params)
        record = @repo.create_state(
          tenant_id: tenant_id, feature_id: FEATURE_ID, entity_key: ENTITY_KEY,
          payload: payload, actor_id: actor_id, idempotency_key: idempotency_key
        )
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_policy')
        append_audit_safe(tenant_id, actor_id, 'policy.created', { policy_id: record[:id], priority: payload['priority'] })
        attach_event(record, tenant_id, 'policy.created')
      end

      def get_policy(tenant_id:, id:)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise RuntimePrimitives::NotFoundError, "SLA policy #{id} not found" unless record && policy_record?(record)

        record
      end

      def list_policies(tenant_id:, limit: 50)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
             .select { |rec| policy_record?(rec) }
      end

      def update_policy(tenant_id:, actor_id:, id:, expected_version:, params:)
        enforce_rate_limit!(tenant_id)
        current = get_policy(tenant_id: tenant_id, id: id)
        merged = build_policy_payload(current[:payload].merge(stringify_keys(params)))
        updated = @repo.update_state(
          tenant_id: tenant_id, feature_id: FEATURE_ID, id: id,
          expected_version: expected_version, payload: merged
        )
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_policy')
        append_audit_safe(tenant_id, actor_id, 'policy.updated', { policy_id: id, version: updated[:version] })
        attach_event(updated, tenant_id, 'policy.updated')
      end

      def delete_policy(tenant_id:, actor_id:, id:)
        enforce_rate_limit!(tenant_id)
        get_policy(tenant_id: tenant_id, id: id)
        @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        append_audit_safe(tenant_id, actor_id, 'policy.deleted', { policy_id: id })
        { deleted: true, id: id.to_s, usage_refunded: false }
      end

      def evaluate_escalation(tenant_id:, actor_id:, params:, idempotency_key: nil)
        enforce_rate_limit!(tenant_id)
        input = validate_evaluation_input(tenant_id, params)
        timers = compute_timers(input)
        decision, latency_ms = RuntimePrimitives.measure_ms { run_hybrid_engine(tenant_id, input, timers) }
        payload = build_evaluation_payload(input, timers, decision, latency_ms)
        record = @repo.create_state(
          tenant_id: tenant_id, feature_id: FEATURE_ID, entity_key: ENTITY_KEY,
          payload: payload, actor_id: actor_id, idempotency_key: idempotency_key
        )
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'evaluate_escalation')
        append_audit_safe(tenant_id, actor_id, 'escalation.evaluated', { evaluation_id: record[:id], tier: decision[:escalation_tier] })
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

      def policy_record?(record)
        payload = record[:payload]
        payload.is_a?(Hash) && payload['record_type'] == 'sla_policy'
      end

      def enforce_rate_limit!(tenant_id)
        return if @rate_limiter.allow?(tenant_id)

        raise RuntimePrimitives::RateLimitError, "Rate limit exceeded for tenant #{tenant_id}"
      end

      def build_policy_payload(raw_params)
        params = stringify_keys(raw_params)
        name = params['name'].to_s.strip
        raise RuntimePrimitives::ValidationError, 'name is required' if name.empty?

        priority = params['priority'].to_s.downcase
        raise RuntimePrimitives::ValidationError, "priority must be one of: #{VALID_PRIORITIES.join(', ')}" unless VALID_PRIORITIES.include?(priority)

        fr_min = positive_int!(params['first_response_minutes'], 'first_response_minutes')
        res_min = positive_int!(params['resolution_minutes'], 'resolution_minutes')
        raise RuntimePrimitives::ValidationError, 'resolution_minutes must be >= first_response_minutes' if res_min < fr_min

        warn_pct = validate_warning_pct(params.fetch('warning_threshold_pct', 80))
        {
          'record_type' => 'sla_policy',
          'name' => name,
          'priority' => priority,
          'first_response_minutes' => fr_min,
          'resolution_minutes' => res_min,
          'warning_threshold_pct' => warn_pct,
          'routing_targets' => normalize_routing_targets(params['routing_targets'])
        }
      end

      def positive_int!(value, field)
        parsed = Integer(value)
        raise RuntimePrimitives::ValidationError, "#{field} must be a positive integer" unless parsed.positive?

        parsed
      rescue ArgumentError, TypeError
        raise RuntimePrimitives::ValidationError, "#{field} must be a positive integer"
      end

      def validate_warning_pct(value)
        parsed = Float(value)
        raise RuntimePrimitives::ValidationError, 'warning_threshold_pct must be between 1 and 99' unless parsed.between?(1.0, 99.0)

        parsed.round(2)
      rescue ArgumentError, TypeError
        raise RuntimePrimitives::ValidationError, 'warning_threshold_pct must be numeric'
      end

      def normalize_routing_targets(raw_targets)
        return DEFAULT_ROUTING_TARGETS.dup unless raw_targets.is_a?(Hash)

        merged = DEFAULT_ROUTING_TARGETS.dup
        raw_targets.each do |tier, target|
          key = tier.to_s.upcase
          merged[key] = target.to_s.strip if ESCALATION_TIERS.include?(key) && !target.to_s.strip.empty?
        end
        merged
      end

      def validate_evaluation_input(tenant_id, raw_params)
        params = stringify_keys(raw_params)
        source_text = params['source_text'].to_s
        raise RuntimePrimitives::ValidationError, 'source_text is required' if source_text.strip.empty?

        policy = resolve_policy_for_eval(tenant_id, params)
        {
          policy_id: params['policy_id']&.to_s,
          policy: policy,
          source_text: source_text,
          created_at: parse_time!(params['created_at'], 'created_at'),
          evaluated_at: params['evaluated_at'] ? parse_time!(params['evaluated_at'], 'evaluated_at') : Time.now.utc,
          first_responded_at: optional_time(params['first_responded_at'], 'first_responded_at'),
          resolved_at: optional_time(params['resolved_at'], 'resolved_at')
        }
      end

      def resolve_policy_for_eval(tenant_id, params)
        return get_policy(tenant_id: tenant_id, id: params['policy_id'])[:payload] if params['policy_id'].to_s != ''

        {
          'priority' => VALID_PRIORITIES.include?(params['priority'].to_s.downcase) ? params['priority'].to_s.downcase : 'medium',
          'first_response_minutes' => positive_int!(params.fetch('first_response_minutes', 60), 'first_response_minutes'),
          'resolution_minutes' => positive_int!(params.fetch('resolution_minutes', 240), 'resolution_minutes'),
          'warning_threshold_pct' => validate_warning_pct(params.fetch('warning_threshold_pct', 80)),
          'routing_targets' => normalize_routing_targets(params['routing_targets'])
        }
      end

      def parse_time!(value, field)
        return value.utc if value.is_a?(Time)
        raise RuntimePrimitives::ValidationError, "#{field} is required" if value.to_s.strip.empty?

        Time.iso8601(value.to_s).utc
      rescue ArgumentError
        raise RuntimePrimitives::ValidationError, "#{field} must be a valid ISO-8601 timestamp"
      end

      def optional_time(value, field)
        return nil if value.nil? || value.to_s.strip.empty?

        parse_time!(value, field)
      end

      def compute_timers(input)
        policy = input[:policy]
        fr_due = input[:created_at] + (policy['first_response_minutes'] * 60)
        res_due = input[:created_at] + (policy['resolution_minutes'] * 60)
        fr_rem = input[:first_responded_at] ? 0 : (fr_due - input[:evaluated_at]).round
        res_rem = input[:resolved_at] ? 0 : (res_due - input[:evaluated_at]).round
        state = resolve_breach_state(input, fr_due, res_due)
        {
          'first_response_due_at' => fr_due.iso8601,
          'resolution_due_at' => res_due.iso8601,
          'first_response_remaining_seconds' => fr_rem,
          'resolution_remaining_seconds' => res_rem,
          'breach_state' => state
        }
      end

      def resolve_breach_state(input, fr_due, res_due)
        now = input[:evaluated_at]
        return 'breached' if (!input[:first_responded_at] && now > fr_due) || (!input[:resolved_at] && now > res_due)

        warn_ratio = input[:policy]['warning_threshold_pct'].to_f / 100.0
        elapsed = (now - input[:created_at]).to_f
        fr_window = (fr_due - input[:created_at]).to_f
        res_window = (res_due - input[:created_at]).to_f
        warn_fr = !input[:first_responded_at] && fr_window.positive? && (elapsed / fr_window) >= warn_ratio
        warn_res = !input[:resolved_at] && res_window.positive? && (elapsed / res_window) >= warn_ratio
        warn_fr || warn_res ? 'warning' : 'ok'
      end

      def run_hybrid_engine(tenant_id, input, timers)
        spans = extract_source_spans(input[:source_text])
        degraded = @degraded_registry.degraded?(tenant_id)
        circuit_open = @circuit_breaker.open?(tenant_id)
        return heuristic_decision(input, timers, spans, 'heuristic_fallback', true) if degraded || circuit_open
        return heuristic_decision(input, timers, spans, 'heuristic', false) if @primary_evaluator.nil?

        invoke_primary_with_fallback(tenant_id, input, timers, spans)
      end

      def invoke_primary_with_fallback(tenant_id, input, timers, spans)
        raw, elapsed_ms = RuntimePrimitives.measure_ms do
          @primary_evaluator.call(input: input, timers: timers, source_spans: spans)
        end
        raise "Primary model exceeded SLA #{SLA_P95_MS}ms" if elapsed_ms > SLA_P95_MS

        @circuit_breaker.record_success(tenant_id)
        calibrate_primary_output(raw, input, timers, spans)
      rescue StandardError
        @circuit_breaker.record_failure(tenant_id)
        heuristic_decision(input, timers, spans, 'heuristic_fallback', true)
      end

      def calibrate_primary_output(raw, input, timers, spans)
        data = stringify_keys(raw)
        tier = ESCALATION_TIERS.include?(data['escalation_tier'].to_s.upcase) ? data['escalation_tier'].to_s.upcase : determine_tier(input, timers)
        confidence = clamp_confidence(data.fetch('confidence', 0.8))
        {
          escalation_tier: tier,
          routing_target: input[:policy]['routing_targets'].fetch(tier, DEFAULT_ROUTING_TARGETS[tier]),
          confidence: confidence,
          source_spans: spans,
          engine_mode: 'r38_structured_output',
          fallback_used: false
        }
      end

      def heuristic_decision(input, timers, spans, mode, fallback_used)
        tier = determine_tier(input, timers)
        base_conf = spans.any? { |s| s['matched_keyword'] } ? 0.82 : 0.64
        base_conf += 0.1 if timers['breach_state'] == 'breached'
        {
          escalation_tier: tier,
          routing_target: input[:policy]['routing_targets'].fetch(tier, DEFAULT_ROUTING_TARGETS[tier]),
          confidence: clamp_confidence(base_conf),
          source_spans: spans,
          engine_mode: mode,
          fallback_used: fallback_used
        }
      end

      def determine_tier(input, timers)
        downcased = input[:source_text].downcase
        return 'EXECUTIVE' if matched_any?(downcased, 'EXECUTIVE')
        return 'L3' if matched_any?(downcased, 'L3') || (timers['breach_state'] == 'breached' && input[:policy]['priority'] == 'critical')
        return 'L2' if matched_any?(downcased, 'L2') || timers['breach_state'] == 'breached' || timers['breach_state'] == 'warning'

        'L1'
      end

      def matched_any?(text, tier)
        TIER_KEYWORDS.fetch(tier, []).any? { |kw| text.include?(kw) }
      end

      def extract_source_spans(source_text)
        spans = []
        downcased = source_text.downcase
        ESCALATION_TIERS.each do |tier|
          TIER_KEYWORDS.fetch(tier, []).each do |keyword|
            idx = downcased.index(keyword)
            next unless idx

            spans << build_span(source_text, idx, idx + keyword.length, keyword)
            break if spans.length >= 4
          end
        end
        spans << build_span(source_text, 0, [source_text.length, 64].min, nil) if spans.empty?
        spans
      end

      def build_span(source_text, start_off, end_off, keyword)
        excerpt = source_text[start_off...end_off].to_s
        {
          'start_offset' => start_off,
          'end_offset' => end_off,
          'excerpt' => excerpt,
          'sha256' => RuntimePrimitives.sha256_hex(excerpt),
          'matched_keyword' => keyword
        }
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

      def append_audit_safe(tenant_id, actor_id, action, payload)
        secret = @signing_secret_provider.call.to_s
        return if secret.bytesize < 32

        @repo.append_audit(
          tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id,
          action: action, payload: payload, signing_secret: secret
        )
      end

      def clamp_confidence(value)
        value.to_f.clamp(0.0, 1.0).round(4)
      end

      def stringify_keys(hash)
        return {} unless hash.is_a?(Hash)

        hash.each_with_object({}) { |(k, v), out| out[k.to_s] = v }
      end
    end
  end
end
