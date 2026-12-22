# frozen_string_literal: true

require 'json'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch8
    # R21-F40: P1 Meridian Revenue OS Platform Integration
    # Manages versioned platform bridges to allowed sibling repositories while
    # enforcing standalone_guaranteed: true under all states (including tenant
    # degraded mode, where sibling webhooks are detached).
    class F40PlatformIntegration
      FEATURE_ID = 'R21-F40'
      ENTITY_KEY = 'chartwebprem_platform_bridges_f40'
      EVENT_TYPE = 'com.meridian.r21.platform_integration.v1'
      CONTRACT_VERSION = 'contracts.platform.sdk.v1'
      ALLOWED_SIBLINGS = %w[R12 R18 R20 R22 R26 R29 R30 R33 R35].freeze

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_bridge(tenant_id:, actor_id:, target_platform:, linked_siblings: [], sdk_version: '1.0.0', idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_bridge_payload(
            tenant_id: tenant_id,
            target_platform: target_platform,
            linked_siblings: linked_siblings,
            sdk_version: sdk_version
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_bridge')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_bridge(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Bridge #{id} not found" unless record

        record
      end

      def list_bridges(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_bridge(tenant_id:, actor_id:, id:, expected_version:, target_platform: nil, linked_siblings: nil, sdk_version: nil)
        guard_tenant!(tenant_id)
        existing = get_bridge(tenant_id: tenant_id, id: id)
        current_payload = existing[:payload]
        next_platform = target_platform.nil? ? current_payload['target_platform'] : target_platform
        next_siblings = linked_siblings.nil? ? current_payload['linked_siblings'] : linked_siblings
        next_sdk = sdk_version.nil? ? current_payload['sdk_version'] : sdk_version

        updated_payload = build_bridge_payload(
          tenant_id: tenant_id,
          target_platform: next_platform,
          linked_siblings: next_siblings,
          sdk_version: next_sdk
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_bridge')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_bridge(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Bridge #{id} not found" unless deleted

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

      def build_bridge_payload(tenant_id:, target_platform:, linked_siblings:, sdk_version:)
        platform = target_platform.to_s.strip
        raise ArgumentError, 'target_platform is required' if platform.empty?

        version = sdk_version.to_s.strip
        raise ArgumentError, 'sdk_version is required' if version.empty?

        normalized_siblings = Array(linked_siblings).map { |s| s.to_s.strip }.reject(&:empty?).uniq.sort
        invalid_siblings = normalized_siblings - ALLOWED_SIBLINGS
        unless invalid_siblings.empty?
          raise ArgumentError, "Unknown sibling repository rejected: #{invalid_siblings.join(', ')}"
        end

        degraded = @degraded_registry.degraded?(tenant_id)
        active_siblings = degraded ? [] : normalized_siblings
        canonical = JSON.generate(
          {
            'target_platform' => platform,
            'linked_siblings' => normalized_siblings,
            'sdk_version' => version
          }
        )

        {
          'contract_version' => CONTRACT_VERSION,
          'target_platform' => platform,
          'linked_siblings' => normalized_siblings,
          'active_siblings' => active_siblings,
          'sdk_version' => version,
          'standalone_guaranteed' => true,
          'degraded_mode' => degraded,
          'bridge_sha256' => Chartwebprem::RuntimePrimitives.sha256_hex(canonical)
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/platform-integration',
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
