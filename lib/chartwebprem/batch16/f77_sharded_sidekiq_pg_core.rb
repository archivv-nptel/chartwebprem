# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch16
    # R21-F77: High-Throughput Sharded Sidekiq & Partitioned PG Core
    # Computes deterministic org-keyed SHA-256 Sidekiq shard queues, validates monthly PG partitions,
    # and routes degraded tenants to default_shared_queue.
    class F77ShardedSidekiqPgCore
      FEATURE_ID = 'R21-F77'
      ENTITY_KEY = 'chartwebprem_shard_topologies_f77'
      EVENT_TYPE = 'com.meridian.r21.high_throughput_sharded_sidekiq_partitioned_pg_core.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      PARTITION_MONTH_PATTERN = /\A20\d{2}-(0[1-9]|1[0-2])\z/
      SHARD_COUNT_RANGE = (2..64).freeze
      DEFAULT_SHARD_COUNT = 16
      MIN_TARGET_MSG_PER_MIN = 100
      DEFAULT_TARGET_MSG_PER_MIN = 10_000

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_topology(tenant_id:, actor_id:, partition_month:, shard_count: DEFAULT_SHARD_COUNT,
                          target_msg_per_min: DEFAULT_TARGET_MSG_PER_MIN, idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_topology_payload(
            tenant_id: tenant_id,
            partition_month: partition_month,
            shard_count: shard_count,
            target_msg_per_min: target_msg_per_min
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
          operation: 'create_topology'
        )
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_topology(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Shard topology #{id} not found" unless record

        record
      end

      def list_topologies(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_topology(tenant_id:, actor_id:, id:, expected_version:, partition_month: nil,
                          shard_count: nil, target_msg_per_min: nil)
        guard_tenant!(tenant_id)
        existing = get_topology(tenant_id: tenant_id, id: id)
        current = existing[:payload]
        updated_payload = build_topology_payload(
          tenant_id: tenant_id,
          partition_month: partition_month.nil? ? current['partition_month'] : partition_month,
          shard_count: shard_count.nil? ? current['shard_count'] : shard_count,
          target_msg_per_min: target_msg_per_min.nil? ? current['target_msg_per_min'] : target_msg_per_min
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
          operation: 'update_topology'
        )
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_topology(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Shard topology #{id} not found" unless deleted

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

      def build_topology_payload(tenant_id:, partition_month:, shard_count:, target_msg_per_min:)
        month = partition_month.to_s.strip
        raise ArgumentError, 'partition_month must match YYYY-MM format (2000-2099)' unless PARTITION_MONTH_PATTERN.match?(month)
        raise ArgumentError, 'shard_count must be an Integer in 2..64' unless shard_count.is_a?(Integer) && SHARD_COUNT_RANGE.cover?(shard_count)

        unless target_msg_per_min.is_a?(Integer) && target_msg_per_min >= MIN_TARGET_MSG_PER_MIN
          raise ArgumentError, "target_msg_per_min must be an Integer >= #{MIN_TARGET_MSG_PER_MIN}"
        end

        shard_index = Digest::SHA256.hexdigest(tenant_id.to_s)[0, 8].to_i(16) % shard_count
        queue_name = "org_shard_#{shard_index}"
        degraded = @degraded_registry.degraded?(tenant_id)
        dispatch_mode = degraded ? 'default_shared_queue' : 'org_keyed_sharded_sidekiq'

        {
          'contract_version' => CONTRACT_VERSION,
          'partition_month' => month,
          'shard_count' => shard_count,
          'target_msg_per_min' => target_msg_per_min,
          'shard_index' => shard_index,
          'queue_name' => queue_name,
          'zero_downtime_ddl' => true,
          'dispatch_mode' => dispatch_mode,
          'degraded_mode' => degraded
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/sharded-sidekiq-pg-core',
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
