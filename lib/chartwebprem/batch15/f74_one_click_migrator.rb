# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch15
    # R21-F74: Zero-Downtime Intercom/Zendesk/Freshdesk One-Click Migrator
    # Checkpoint-resumable encrypted parallel ETL migration jobs with degraded-mode checkpoint pausing.
    class F74OneClickMigrator
      FEATURE_ID = 'R21-F74'
      ENTITY_KEY = 'chartwebprem_migration_jobs_f74'
      EVENT_TYPE = 'com.meridian.r21.zero_downtime_intercom_zendesk_freshdesk_one_click_migrator.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      SOURCES = %w[intercom zendesk freshdesk].freeze

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_job(tenant_id:, actor_id:, source_platform:, checkpoint_cursor: 'cursor_0',
                     tickets_imported: 0, kb_articles_imported: 0, idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_job_payload(
            tenant_id: tenant_id,
            source_platform: source_platform,
            checkpoint_cursor: checkpoint_cursor,
            tickets_imported: tickets_imported,
            kb_articles_imported: kb_articles_imported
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_job')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_job(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Migration job #{id} not found" unless record

        record
      end

      def list_jobs(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_job(tenant_id:, actor_id:, id:, expected_version:, source_platform: nil,
                     checkpoint_cursor: nil, tickets_imported: nil, kb_articles_imported: nil)
        guard_tenant!(tenant_id)
        existing = get_job(tenant_id: tenant_id, id: id)
        p = existing[:payload]
        updated_payload = build_job_payload(
          tenant_id: tenant_id,
          source_platform: source_platform.nil? ? p['source_platform'] : source_platform,
          checkpoint_cursor: checkpoint_cursor.nil? ? p['checkpoint_cursor'] : checkpoint_cursor,
          tickets_imported: tickets_imported.nil? ? p['tickets_imported'] : tickets_imported,
          kb_articles_imported: kb_articles_imported.nil? ? p['kb_articles_imported'] : kb_articles_imported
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_job')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_job(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Migration job #{id} not found" unless deleted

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

      def build_job_payload(tenant_id:, source_platform:, checkpoint_cursor:, tickets_imported:, kb_articles_imported:)
        source = source_platform.to_s.strip.downcase
        raise ArgumentError, "Unsupported source_platform: #{source_platform}" unless SOURCES.include?(source)

        raise ArgumentError, 'checkpoint_cursor must be a non-empty String' unless checkpoint_cursor.is_a?(String) && !checkpoint_cursor.strip.empty?

        raise ArgumentError, 'tickets_imported must be a non-negative Integer' unless tickets_imported.is_a?(Integer) && tickets_imported >= 0

        unless kb_articles_imported.is_a?(Integer) && kb_articles_imported >= 0
          raise ArgumentError, 'kb_articles_imported must be a non-negative Integer'
        end

        degraded = @degraded_registry.degraded?(tenant_id)
        etl_state = degraded ? 'checkpoint_paused' : 'parallel_etl_running'

        {
          'contract_version' => CONTRACT_VERSION,
          'source_platform' => source,
          'checkpoint_cursor' => checkpoint_cursor.strip,
          'tickets_imported' => tickets_imported,
          'kb_articles_imported' => kb_articles_imported,
          'transient_encrypted' => true,
          'checkpoint_resumable' => true,
          'etl_state' => etl_state,
          'degraded_mode' => degraded
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/one-click-migrator',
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
