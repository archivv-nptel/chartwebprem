# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch8
    # R21-F36: Active-Active Multi-Region Geo-Replication
    # Tenant home-region routing table, data-residency lock enforcement, < 80ms TTFB SLA check,
    # and degraded-mode home-region read-only fallback.
    class F36MultiRegion
      FEATURE_ID = 'R21-F36'
      ENTITY_KEY = 'chartwebprem_regional_shard_directory_f36'
      EVENT_TYPE = 'com.meridian.r21.active_active_multi_region_geo_replication.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      SUPPORTED_REGIONS = %w[us-east-1 eu-central-1 ap-south-1 ap-southeast-1 sa-east-1].freeze
      MAX_TTFB_SLA_MS = 80

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_shard(tenant_id:, actor_id:, home_region:, replica_regions: [], residency_locked: true, edge_ttfb_ms: 32, idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_shard_payload(
            tenant_id: tenant_id,
            home_region: home_region,
            replica_regions: replica_regions,
            residency_locked: residency_locked,
            edge_ttfb_ms: edge_ttfb_ms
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_shard')
        build_envelope(record: record, latency_ms: latency_ms, action: 'provisioned')
      end

      def get_shard(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Shard #{id} not found" unless record

        record
      end

      def list_shards(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_shard(tenant_id:, actor_id:, id:, expected_version:, replica_regions: nil, edge_ttfb_ms: nil)
        guard_tenant!(tenant_id)
        existing = get_shard(tenant_id: tenant_id, id: id)
        p = existing[:payload]
        updated_payload = build_shard_payload(
          tenant_id: tenant_id,
          home_region: p['home_region'],
          replica_regions: replica_regions.nil? ? p['replica_regions'] : replica_regions,
          residency_locked: p['residency_locked'],
          edge_ttfb_ms: edge_ttfb_ms.nil? ? p['edge_ttfb_ms'] : edge_ttfb_ms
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_shard')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_shard(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Shard #{id} not found" unless deleted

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

      def build_shard_payload(tenant_id:, home_region:, replica_regions:, residency_locked:, edge_ttfb_ms:)
        home = home_region.to_s.strip.downcase
        raise ArgumentError, "Unsupported home_region: #{home_region}" unless SUPPORTED_REGIONS.include?(home)

        replicas = Array(replica_regions).map { |r| r.to_s.strip.downcase }.uniq.reject { |r| r == home }
        replicas.each do |r|
          raise ArgumentError, "Unsupported replica_region: #{r}" unless SUPPORTED_REGIONS.include?(r)
        end

        locked = residency_locked == true
        raise ArgumentError, 'Cross-region replicas forbidden when residency_locked is true' if locked && !replicas.empty?

        ttfb = Integer(edge_ttfb_ms)
        raise ArgumentError, 'edge_ttfb_ms must be >= 0' if ttfb.negative?

        degraded = @degraded_registry.degraded?(tenant_id)
        {
          'contract_version' => CONTRACT_VERSION,
          'home_region' => home,
          'replica_regions' => degraded ? [] : replicas,
          'residency_locked' => locked,
          'edge_ttfb_ms' => ttfb,
          'sla_met' => ttfb < MAX_TTFB_SLA_MS,
          'routing_mode' => degraded ? 'home_region_read_only' : 'active_active',
          'degraded_mode' => degraded
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/multi-region',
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
