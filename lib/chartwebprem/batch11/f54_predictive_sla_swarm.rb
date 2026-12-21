# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch11
    # R21-F54: Predictive SLA Breach & Auto-Swarm Escalation
    # Manager-scoped escalation with an anti-alert-fatigue gate (inside alert window
    # and probability >= 0.7) and degraded-mode threshold-only alerting.
    class F54PredictiveSlaSwarm
      FEATURE_ID = 'R21-F54'
      ENTITY_KEY = 'chartwebprem_sla_swarms_f54'
      EVENT_TYPE = 'com.meridian.r21.predictive_sla_breach_auto_swarm_escalation.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      DEFAULT_ALERT_WINDOW_MINUTES = 15
      PROBABILITY_THRESHOLD = 0.7

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_swarm(tenant_id:, actor_id:, ticket_id:, minutes_remaining:, predicted_breach_probability:,
                       manager_id:, alert_window_minutes: DEFAULT_ALERT_WINDOW_MINUTES, idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_swarm_payload(
            tenant_id: tenant_id,
            ticket_id: ticket_id,
            minutes_remaining: minutes_remaining,
            predicted_breach_probability: predicted_breach_probability,
            alert_window_minutes: alert_window_minutes,
            manager_id: manager_id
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_swarm')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_swarm(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "SLA swarm #{id} not found" unless record

        record
      end

      def list_swarms(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_swarm(tenant_id:, actor_id:, id:, expected_version:, minutes_remaining: nil,
                       predicted_breach_probability: nil, alert_window_minutes: nil, manager_id: nil)
        guard_tenant!(tenant_id)
        existing = get_swarm(tenant_id: tenant_id, id: id)
        current = existing[:payload]
        updated_payload = build_swarm_payload(
          tenant_id: tenant_id,
          ticket_id: current['ticket_id'],
          minutes_remaining: minutes_remaining.nil? ? current['minutes_remaining'] : minutes_remaining,
          predicted_breach_probability: if predicted_breach_probability.nil?
                                          current['predicted_breach_probability']
                                        else
                                          predicted_breach_probability
                                        end,
          alert_window_minutes: alert_window_minutes.nil? ? current['alert_window_minutes'] : alert_window_minutes,
          manager_id: manager_id.nil? ? current['manager_id'] : manager_id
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_swarm')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_swarm(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "SLA swarm #{id} not found" unless deleted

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

      def build_swarm_payload(tenant_id:, ticket_id:, minutes_remaining:, predicted_breach_probability:,
                              alert_window_minutes:, manager_id:)
        tid = ticket_id.to_s.strip
        raise ArgumentError, 'ticket_id is required' if tid.empty?

        mid = manager_id.to_s.strip
        raise ArgumentError, 'manager_id is required' if mid.empty?

        mins = parse_non_negative_integer(minutes_remaining, 'minutes_remaining')
        window = parse_window_minutes(alert_window_minutes)
        prob = parse_probability(predicted_breach_probability)

        degraded = @degraded_registry.degraded?(tenant_id)
        within_window = mins <= window
        swarm_triggered = if degraded
                            within_window
                          else
                            within_window && (prob >= PROBABILITY_THRESHOLD)
                          end

        {
          'contract_version' => CONTRACT_VERSION,
          'ticket_id' => tid,
          'manager_id' => mid,
          'minutes_remaining' => mins,
          'predicted_breach_probability' => prob,
          'alert_window_minutes' => window,
          'swarm_triggered' => swarm_triggered,
          'alert_scope' => 'manager_scoped',
          'escalation_state' => swarm_triggered ? 'swarm_active' : 'monitoring',
          'alert_mode' => degraded ? 'threshold_only_alert' : 'predictive_and_window',
          'degraded_mode' => degraded
        }
      end

      def parse_non_negative_integer(value, field_name)
        parsed = Integer(value)
        raise ArgumentError, "#{field_name} must be an integer >= 0" if parsed.negative?

        parsed
      rescue TypeError, ArgumentError
        raise ArgumentError, "#{field_name} must be an integer >= 0"
      end

      def parse_window_minutes(value)
        window = Integer(value)
        raise ArgumentError, 'alert_window_minutes must be between 1 and 60' unless window.between?(1, 60)

        window
      rescue TypeError, ArgumentError
        raise ArgumentError, 'alert_window_minutes must be between 1 and 60'
      end

      def parse_probability(value)
        prob = Float(value)
        raise ArgumentError, 'predicted_breach_probability must be between 0.0 and 1.0' unless prob.finite? && prob.between?(0.0, 1.0)

        prob
      rescue TypeError, ArgumentError
        raise ArgumentError, 'predicted_breach_probability must be between 0.0 and 1.0'
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/predictive-sla-swarm',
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
  end
end
