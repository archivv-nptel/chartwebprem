# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch10
    # R21-F46: Autonomous Post-Resolution Follow-Up & Reopen Guard
    # Single gentle 72h follow-up check with opt-out compliance, honest resolution
    # billing eligibility (reopened within 72h revokes billing), and degraded pause.
    class F46ReopenGuard
      FEATURE_ID = 'R21-F46'
      ENTITY_KEY = 'chartwebprem_reopen_guards_f46'
      EVENT_TYPE = 'com.meridian.r21.autonomous_post_resolution_follow_up_reopen_guard.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      OUTCOMES = %w[pending_check confirmed_resolved reopened].freeze

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_guard(tenant_id:, actor_id:, ticket_id:, follow_up_window_hours: 72,
                       customer_opted_out: false, outcome: 'pending_check', idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_guard_payload(
            tenant_id: tenant_id,
            ticket_id: ticket_id,
            follow_up_window_hours: follow_up_window_hours,
            customer_opted_out: customer_opted_out,
            outcome: outcome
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_guard')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_guard(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Reopen guard #{id} not found" unless record

        record
      end

      def list_guards(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_guard(tenant_id:, actor_id:, id:, expected_version:, outcome: nil, customer_opted_out: nil)
        guard_tenant!(tenant_id)
        existing = get_guard(tenant_id: tenant_id, id: id)
        p = existing[:payload]
        updated_payload = build_guard_payload(
          tenant_id: tenant_id,
          ticket_id: p['ticket_id'],
          follow_up_window_hours: p['follow_up_window_hours'],
          customer_opted_out: customer_opted_out.nil? ? p['customer_opted_out'] : customer_opted_out,
          outcome: outcome.nil? ? p['outcome'] : outcome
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_guard')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_guard(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Reopen guard #{id} not found" unless deleted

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

      def build_guard_payload(tenant_id:, ticket_id:, follow_up_window_hours:, customer_opted_out:, outcome:)
        tid = ticket_id.to_s.strip
        raise ArgumentError, 'ticket_id is required' if tid.empty?

        hours = Integer(follow_up_window_hours)
        raise ArgumentError, 'follow_up_window_hours must be between 1 and 168' unless hours.between?(1, 168)

        out = outcome.to_s.strip
        raise ArgumentError, "Unsupported outcome: #{outcome}" unless OUTCOMES.include?(out)

        opted_out = customer_opted_out == true
        degraded = @degraded_registry.degraded?(tenant_id)
        guard_state = if degraded
                        'follow_up_paused'
                      elsif opted_out
                        'suppressed_opt_out'
                      else
                        out
                      end

        {
          'contract_version' => CONTRACT_VERSION,
          'ticket_id' => tid,
          'follow_up_window_hours' => hours,
          'max_gentle_checks' => 1,
          'customer_opted_out' => opted_out,
          'outcome' => out,
          'guard_state' => guard_state,
          'billing_eligible' => out == 'confirmed_resolved',
          'degraded_mode' => degraded
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/reopen-guard',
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
