# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module RuntimePrimitives
    unless const_defined?(:AuthorizationError, false)
      class AuthorizationError < ForbiddenError; end
    end
  end

  module Batch16
    # R21-F78: Sovereign Air-Gapped & Regional Data-Residency Mode
    # Enforces strict regional residency, zero cross-border egress, compliance frameworks,
    # and degraded-mode local air-gapped LLM routing.
    class F78SovereignResidency
      FEATURE_ID = 'R21-F78'
      ENTITY_KEY = 'chartwebprem_sovereign_residencies_f78'
      EVENT_TYPE = 'com.meridian.r21.sovereign_air_gapped_regional_data_residency_mode.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      REGIONS = %w[eu-central in-mumbai us-gov-il4 on-prem-airgap].freeze
      COMPLIANCE_FRAMEWORKS = %w[GDPR DPDP IL4].freeze

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_policy(tenant_id:, actor_id:, data_residency_region:, air_gapped: false,
                        requested_egress_region: nil, idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_policy_payload(
            tenant_id: tenant_id,
            data_residency_region: data_residency_region,
            air_gapped: air_gapped,
            requested_egress_region: requested_egress_region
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
          operation: 'create_policy'
        )
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_policy(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Sovereign residency policy #{id} not found" unless record

        record
      end

      def list_policies(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_policy(tenant_id:, actor_id:, id:, expected_version:, data_residency_region: nil,
                        air_gapped: nil, requested_egress_region: nil)
        guard_tenant!(tenant_id)
        existing = get_policy(tenant_id: tenant_id, id: id)
        current = existing[:payload]
        updated_payload = build_policy_payload(
          tenant_id: tenant_id,
          data_residency_region: data_residency_region.nil? ? current['data_residency_region'] : data_residency_region,
          air_gapped: air_gapped.nil? ? current['air_gapped'] : air_gapped,
          requested_egress_region: requested_egress_region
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
          operation: 'update_policy'
        )
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_policy(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Sovereign residency policy #{id} not found" unless deleted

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

      def build_policy_payload(tenant_id:, data_residency_region:, air_gapped:, requested_egress_region:)
        region = data_residency_region.to_s.strip
        raise ArgumentError, "data_residency_region must be one of #{REGIONS.join(', ')}" unless REGIONS.include?(region)

        egress = requested_egress_region.to_s.strip
        if !egress.empty? && egress != region
          raise Chartwebprem::RuntimePrimitives::AuthorizationError,
                'Cross-border egress blocked by sovereign residency policy'
        end

        degraded = @degraded_registry.degraded?(tenant_id)
        llm_routing_mode = degraded ? 'local_r38_airgap_only' : 'sovereign_geo_sharded'

        {
          'contract_version' => CONTRACT_VERSION,
          'data_residency_region' => region,
          'air_gapped' => air_gapped == true,
          'requested_egress_region' => egress.empty? ? nil : egress,
          'cross_border_egress_allowed' => false,
          'compliance_frameworks' => COMPLIANCE_FRAMEWORKS.dup,
          'llm_routing_mode' => llm_routing_mode,
          'degraded_mode' => degraded
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/sovereign-residency',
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
