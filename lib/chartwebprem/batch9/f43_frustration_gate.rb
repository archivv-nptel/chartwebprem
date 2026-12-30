# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch9
    # R21-F43: Real-Time Frustration & Churn-Risk Escalation Gate
    # Evaluates conversation frustration score (with VIP multiplier), AI loop count,
    # and per-tenant degraded-mode state to gate routing between AI and human senior queue.
    class F43FrustrationGate
      FEATURE_ID = 'R21-F43'
      ENTITY_KEY = 'chartwebprem_frustration_gates_f43'
      EVENT_TYPE = 'com.meridian.r21.real_time_frustration_churn_risk_escalation_gate.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      VIP_MULTIPLIER = 1.25
      DEFAULT_THRESHOLD = 0.75
      DEFAULT_MAX_LOOPS = 3

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def evaluate_ticket(
        tenant_id:,
        actor_id:,
        ticket_id:,
        frustration_score:,
        ai_loop_count: 0,
        vip_account: false,
        threshold: DEFAULT_THRESHOLD,
        max_loops: DEFAULT_MAX_LOOPS,
        idempotency_key: nil
      )
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_gate_payload(
            tenant_id: tenant_id,
            ticket_id: ticket_id,
            frustration_score: frustration_score,
            ai_loop_count: ai_loop_count,
            vip_account: vip_account,
            threshold: threshold,
            max_loops: max_loops
          )
        end

        record = @repo.create_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          entity_key: ENTITY_KEY,
          payload: payload,
          actor_id: actor_id,
          idempotency_key: idempotency_key
        )
        @repo.record_usage(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          actor_id: actor_id,
          units: 1,
          operation: 'evaluate_ticket'
        )
        build_envelope(record: record, latency_ms: latency_ms, action: 'evaluated')
      end

      def get_gate(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Frustration gate #{id} not found" unless record

        record
      end

      def list_gates(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_gate(
        tenant_id:,
        actor_id:,
        id:,
        expected_version:,
        frustration_score: nil,
        ai_loop_count: nil,
        vip_account: nil,
        threshold: nil,
        max_loops: nil
      )
        guard_tenant!(tenant_id)
        existing = get_gate(tenant_id: tenant_id, id: id)
        p = existing[:payload]
        updated_payload = build_gate_payload(
          tenant_id: tenant_id,
          ticket_id: p['ticket_id'],
          frustration_score: frustration_score.nil? ? p['frustration_score'] : frustration_score,
          ai_loop_count: ai_loop_count.nil? ? p['ai_loop_count'] : ai_loop_count,
          vip_account: vip_account.nil? ? p['vip_account'] : vip_account,
          threshold: threshold.nil? ? p['threshold'] : threshold,
          max_loops: max_loops.nil? ? p['max_loops'] : max_loops
        )

        updated, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          @repo.update_state(
            tenant_id: tenant_id,
            feature_id: FEATURE_ID,
            id: id,
            expected_version: expected_version,
            payload: updated_payload
          )
        end
        @repo.record_usage(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          actor_id: actor_id,
          units: 1,
          operation: 'update_gate'
        )
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_gate(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Frustration gate #{id} not found" unless deleted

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

      def build_gate_payload(tenant_id:, ticket_id:, frustration_score:, ai_loop_count:, vip_account:, threshold:, max_loops:)
        normalized_ticket = ticket_id.to_s.strip
        raise ArgumentError, 'ticket_id must not be blank' if normalized_ticket.empty?

        score = Float(frustration_score)
        raise ArgumentError, 'frustration_score must be between 0.0 and 1.0' unless score.between?(0.0, 1.0)

        loops = Integer(ai_loop_count)
        raise ArgumentError, 'ai_loop_count must be >= 0' if loops.negative?

        gate_threshold = Float(threshold)
        raise ArgumentError, 'threshold must be between 0.1 and 1.0' unless gate_threshold.between?(0.1, 1.0)

        loop_limit = Integer(max_loops)
        raise ArgumentError, 'max_loops must be >= 1' if loop_limit < 1

        vip = vip_account == true
        effective_score = [score * (vip ? VIP_MULTIPLIER : 1.0), 1.0].min.round(4)
        degraded = @degraded_registry.degraded?(tenant_id)
        escalate = degraded || effective_score >= gate_threshold || loops >= loop_limit
        reason = escalation_reason(
          degraded: degraded,
          effective_score: effective_score,
          gate_threshold: gate_threshold,
          loops: loops,
          loop_limit: loop_limit
        )

        {
          'contract_version' => CONTRACT_VERSION,
          'ticket_id' => normalized_ticket,
          'frustration_score' => score.round(4),
          'effective_score' => effective_score,
          'ai_loop_count' => loops,
          'vip_account' => vip,
          'threshold' => gate_threshold.round(4),
          'max_loops' => loop_limit,
          'escalate' => escalate,
          'routing_target' => escalate ? 'human_senior_queue' : 'ai_agent',
          'escalation_reason' => reason,
          'degraded_mode' => degraded
        }
      end

      def escalation_reason(degraded:, effective_score:, gate_threshold:, loops:, loop_limit:)
        return 'degraded_mode_fail_safe' if degraded
        return 'frustration_threshold_exceeded' if effective_score >= gate_threshold
        return 'ai_loop_limit_reached' if loops >= loop_limit

        'within_thresholds'
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/frustration-gate',
          subject: record[:id],
          tenant_id: record[:tenant_id],
          data: {
            action: action,
            version: record[:version],
            entity_key: ENTITY_KEY,
            escalate: record[:payload]['escalate'],
            routing_target: record[:payload]['routing_target']
          }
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
  end
end
