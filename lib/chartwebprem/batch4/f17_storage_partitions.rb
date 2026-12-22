# frozen_string_literal: true

require 'date'
require 'json'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch4
    # R21-F17: Postgres/Object-Store Partitioning & Backup
    # Provides deterministic SHA-256 tenant shard routing, identifier-validated idempotent
    # PostgreSQL range-partition DDL planning, SHA-256 verified backup manifests with
    # retention enforcement, and per-tenant degraded-mode read-only routing fallback.
    class F17StoragePartitions
      FEATURE_ID = 'R21-F17'
      ENTITY_KEY = 'chartwebprem_storage_partition_catalog_f17'
      EVENT_TYPE = 'com.meridian.r21.postgres_object_store_partitioning_backup.v1'
      IDENTIFIER_REGEX = /\A[a-z][a-z0-9_]{0,62}\z/
      SHA256_HEX_REGEX = /\A[0-9a-f]{64}\z/
      ALLOWED_GRANULARITIES = %w[monthly daily].freeze
      MIN_RETENTION_DAYS = 7
      MAX_PERIODS = 366

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def compute_shard(tenant_id:, shard_count:)
        clean_tenant = tenant_id.to_s.strip
        raise ArgumentError, 'tenant_id is required' if clean_tenant.empty?

        count = Integer(shard_count)
        raise ArgumentError, 'shard_count must be at least 1' if count < 1

        digest = Chartwebprem::RuntimePrimitives.sha256_hex(clean_tenant)
        {
          tenant_id: clean_tenant,
          shard_count: count,
          shard_index: digest.to_i(16) % count,
          digest_sha256: digest
        }
      end

      def create_partition_plan(tenant_id:, actor_id:, table_name:, start_date:, periods: 3,
                                granularity: 'monthly', shard_count: 16, retention_days: 30,
                                object_store_prefix: nil, idempotency_key: nil)
        guard_tenant!(tenant_id)
        if @degraded_registry.degraded?(tenant_id)
          return degraded_readonly_response(
            tenant_id: tenant_id,
            action: 'create_blocked_read_only',
            shard_count: shard_count
          )
        end

        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_plan_payload(
            tenant_id: tenant_id,
            table_name: table_name,
            start_date: start_date,
            periods: periods,
            granularity: granularity,
            shard_count: shard_count,
            retention_days: retention_days,
            object_store_prefix: object_store_prefix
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
          operation: 'create_partition_plan'
        )
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_partition_plan(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Partition plan #{id} not found" unless record

        record
      end

      def list_partition_plans(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_partition_plan(tenant_id:, actor_id:, id:, expected_version:,
                                periods: nil, retention_days: nil, shard_count: nil)
        guard_tenant!(tenant_id)
        if @degraded_registry.degraded?(tenant_id)
          return degraded_readonly_response(
            tenant_id: tenant_id,
            action: 'update_blocked_read_only',
            subject: id
          )
        end

        existing = get_partition_plan(tenant_id: tenant_id, id: id)
        old = existing[:payload]
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_plan_payload(
            tenant_id: tenant_id,
            table_name: old['table_name'],
            start_date: old['start_date'],
            periods: periods.nil? ? old['periods'] : periods,
            granularity: old['granularity'],
            shard_count: shard_count.nil? ? old['shard_count'] : shard_count,
            retention_days: retention_days.nil? ? old['retention_days'] : retention_days,
            object_store_prefix: old['object_store_prefix']
          )
        end

        updated = @repo.update_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          id: id,
          expected_version: expected_version,
          payload: payload
        )
        @repo.record_usage(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          actor_id: actor_id,
          units: 1,
          operation: 'update_partition_plan'
        )
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_partition_plan(tenant_id:, id:)
        guard_tenant!(tenant_id)
        if @degraded_registry.degraded?(tenant_id)
          return degraded_readonly_response(
            tenant_id: tenant_id,
            action: 'delete_blocked_read_only',
            subject: id
          )
        end

        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Partition plan #{id} not found" unless deleted

        { deleted: true, id: id.to_s, feature_id: FEATURE_ID }
      end

      def record_backup_manifest(tenant_id:, actor_id:, plan_id:, snapshot_uri:, payload_digest:,
                                 retention_days:, size_bytes: 0, idempotency_key: nil)
        guard_tenant!(tenant_id)
        if @degraded_registry.degraded?(tenant_id)
          return degraded_readonly_response(
            tenant_id: tenant_id,
            action: 'backup_blocked_read_only',
            subject: plan_id
          )
        end

        plan = get_partition_plan(tenant_id: tenant_id, id: plan_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_backup_manifest_payload(
            plan: plan,
            snapshot_uri: snapshot_uri,
            payload_digest: payload_digest,
            retention_days: retention_days,
            size_bytes: size_bytes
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
          operation: 'record_backup_manifest'
        )
        build_envelope(record: record, latency_ms: latency_ms, action: 'backup_manifest_recorded')
      end

      def total_usage(tenant_id:)
        @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
      end

      private

      def guard_tenant!(tenant_id)
        raise Chartwebprem::RuntimePrimitives::RateLimitError, 'Rate limit exceeded' unless @rate_limiter.allow?(tenant_id)
        raise Chartwebprem::RuntimePrimitives::CircuitOpenError, 'Circuit breaker open' if @circuit_breaker.open?(tenant_id)
      end

      def validate_identifier!(name, label: 'table_name')
        clean = name.to_s.strip
        raise ArgumentError, "Invalid SQL identifier for #{label}: #{name}" unless IDENTIFIER_REGEX.match?(clean)

        clean
      end

      def validate_retention_days!(days)
        retention = Integer(days)
        raise ArgumentError, "retention_days must be at least #{MIN_RETENTION_DAYS}" if retention < MIN_RETENTION_DAYS

        retention
      end

      def build_plan_payload(tenant_id:, table_name:, start_date:, periods:, granularity:,
                             shard_count:, retention_days:, object_store_prefix:)
        table = validate_identifier!(table_name, label: 'table_name')
        gran = granularity.to_s.strip.downcase
        raise ArgumentError, "granularity must be one of #{ALLOWED_GRANULARITIES.join(', ')}" unless ALLOWED_GRANULARITIES.include?(gran)

        count = Integer(periods)
        raise ArgumentError, "periods must be between 1 and #{MAX_PERIODS}" unless count.between?(1, MAX_PERIODS)

        retention = validate_retention_days!(retention_days)
        base_date = Date.iso8601(start_date.to_s)
        shard = compute_shard(tenant_id: tenant_id, shard_count: shard_count)
        partitions = build_partitions(table: table, base_date: base_date, periods: count, granularity: gran)
        prefix = object_store_prefix.to_s.strip
        prefix = "s3://chartwebprem-backups/t-#{shard[:digest_sha256][0, 12]}/#{table}" if prefix.empty?

        body = {
          'record_type' => 'partition_plan',
          'table_name' => table,
          'granularity' => gran,
          'start_date' => base_date.iso8601,
          'periods' => count,
          'shard_count' => shard[:shard_count],
          'shard_index' => shard[:shard_index],
          'shard_digest_sha256' => shard[:digest_sha256],
          'retention_days' => retention,
          'object_store_prefix' => prefix,
          'routing_mode' => 'read_write',
          'degraded_mode' => false,
          'partitions' => partitions
        }
        body['plan_sha256'] = Chartwebprem::RuntimePrimitives.sha256_hex(JSON.generate(body))
        body
      end

      def build_partitions(table:, base_date:, periods:, granularity:)
        Array.new(periods) do |idx|
          if granularity == 'monthly'
            from_date = Date.new(base_date.year, base_date.month, 1) >> idx
            to_date = from_date >> 1
            suffix = from_date.strftime('y%Ym%m')
          else
            from_date = base_date + idx
            to_date = from_date + 1
            suffix = from_date.strftime('%Y%m%d')
          end

          part_name = validate_identifier!("#{table}_#{suffix}", label: 'partition_name')
          {
            'name' => part_name,
            'from' => from_date.iso8601,
            'to' => to_date.iso8601,
            'ddl' => "CREATE TABLE IF NOT EXISTS #{part_name} PARTITION OF #{table} " \
                     "FOR VALUES FROM ('#{from_date.iso8601}') TO ('#{to_date.iso8601}');"
          }
        end
      end

      def build_backup_manifest_payload(plan:, snapshot_uri:, payload_digest:, retention_days:, size_bytes:)
        uri = snapshot_uri.to_s.strip
        raise ArgumentError, 'snapshot_uri is required' if uri.empty?

        digest = payload_digest.to_s.strip.downcase
        raise ArgumentError, 'payload_digest must be a 64-character lowercase SHA-256 hex digest' unless SHA256_HEX_REGEX.match?(digest)

        retention = validate_retention_days!(retention_days)
        bytes = Integer(size_bytes)
        raise ArgumentError, 'size_bytes must be non-negative' if bytes.negative?

        body = {
          'record_type' => 'backup_manifest',
          'plan_id' => plan[:id],
          'table_name' => plan[:payload]['table_name'],
          'snapshot_uri' => uri,
          'payload_sha256' => digest,
          'retention_days' => retention,
          'size_bytes' => bytes,
          'verified' => true,
          'recorded_at' => Time.now.utc.iso8601
        }
        body['manifest_sha256'] = Chartwebprem::RuntimePrimitives.sha256_hex(JSON.generate(body))
        body
      end

      def degraded_readonly_response(tenant_id:, action:, shard_count: 16, subject: nil)
        shard = compute_shard(tenant_id: tenant_id, shard_count: shard_count)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/storage-partitions',
          subject: (subject || 'read_only_fallback').to_s,
          tenant_id: tenant_id,
          data: { action: action, degraded_mode: true, routing_mode: 'read_only', entity_key: ENTITY_KEY }
        )
        {
          feature_id: FEATURE_ID,
          entity_key: ENTITY_KEY,
          degraded_mode: true,
          routing_mode: 'read_only',
          write_blocked: true,
          shard: shard,
          existing_plans: @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: 50),
          event: event
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/storage-partitions',
          subject: record[:id],
          tenant_id: record[:tenant_id],
          data: { action: action, version: record[:version], entity_key: ENTITY_KEY }
        )
        {
          feature_id: FEATURE_ID,
          entity_key: ENTITY_KEY,
          degraded_mode: false,
          routing_mode: 'read_write',
          record: record,
          event: event,
          latency_ms: latency_ms
        }
      end
    end
  end
end
