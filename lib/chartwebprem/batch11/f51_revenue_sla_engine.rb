# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch11
    # R21-F51: R26 Revenue-Tier & Renewal-Aware SLA Engine
    # Computes dynamic SLA response targets weighted by read-only ARR tier and
    # renewal proximity (<=60 days halves target, floor 5m), with degraded cached tier fallback.
    class F51RevenueSlaEngine
      FEATURE_ID = 'R21-F51'
      ENTITY_KEY = 'chartwebprem_revenue_slas_f51'
      EVENT_TYPE = 'com.meridian.r21.r26_revenue_tier_renewal_aware_sla_engine.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      BASE_TARGETS_MINUTES = { 'free' => 240, 'pro' => 60, 'enterprise' => 15 }.freeze

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_sla_policy(tenant_id:, actor_id:, account_external_id:, arr_tier:,
                            days_to_renewal: 180, idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_policy_payload(
            tenant_id: tenant_id,
            account_external_id: account_external_id,
            arr_tier: arr_tier,
            days_to_renewal: days_to_renewal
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_sla_policy')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_sla_policy(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Revenue SLA policy #{id} not found" unless record

        record
      end

      def list_sla_policies(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_sla_policy(tenant_id:, actor_id:, id:, expected_version:, arr_tier: nil, days_to_renewal: nil)
        guard_tenant!(tenant_id)
        existing = get_sla_policy(tenant_id: tenant_id, id: id)
        p = existing[:payload]
        updated_payload = build_policy_payload(
          tenant_id: tenant_id,
          account_external_id: p['account_external_id'],
          arr_tier: arr_tier.nil? ? p['arr_tier'] : arr_tier,
          days_to_renewal: days_to_renewal.nil? ? p['days_to_renewal'] : days_to_renewal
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_sla_policy')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_sla_policy(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Revenue SLA policy #{id} not found" unless deleted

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

      def build_policy_payload(tenant_id:, account_external_id:, arr_tier:, days_to_renewal:)
        acct_ext = account_external_id.to_s.strip
        raise ArgumentError, 'account_external_id is required' if acct_ext.empty?

        tier = arr_tier.to_s.strip
        raise ArgumentError, "Unsupported arr_tier: #{arr_tier}" unless BASE_TARGETS_MINUTES.key?(tier)

        days = Integer(days_to_renewal)
        raise ArgumentError, 'days_to_renewal must be >= 0' if days.negative?

        base_target = BASE_TARGETS_MINUTES[tier]
        renewal_boost = days <= 60
        target = renewal_boost ? [base_target / 2, 5].max : base_target
        degraded = @degraded_registry.degraded?(tenant_id)

        {
          'contract_version' => CONTRACT_VERSION,
          'account_external_id' => acct_ext,
          'arr_tier' => tier,
          'days_to_renewal' => days,
          'renewal_boost_applied' => renewal_boost,
          'target_response_minutes' => target,
          'tier_source' => degraded ? 'cached_tier_fallback' : 'r26_live_tier',
          'degraded_mode' => degraded
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/revenue-sla-engine',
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
