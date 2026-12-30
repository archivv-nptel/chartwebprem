# frozen_string_literal: true

require 'json'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch8
    # R21-F39: Native Offline-First Desktop Application
    # Validates Tauri 2 desktop client registration with SQLCipher support,
    # performs deterministic sync delta reconciliation with revision conflict detection,
    # enforces local_offline_only in tenant degraded mode, and persists state via
    # ActiveRecordRepository with Idempotency-Key, optimistic locking, and immutable usage ledger.
    class F39DesktopApp
      FEATURE_ID = 'R21-F39'
      ENTITY_KEY = 'chartwebprem_desktop_clients_f39'
      EVENT_TYPE = 'com.meridian.r21.native_desktop_application.v1'
      CONTRACT_VERSION = 'contracts.desktop.shell.v1'
      ALLOWED_PLATFORMS = %w[macos windows linux].freeze

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def register_client(tenant_id:, actor_id:, platform:, app_version:, sqlcipher_enabled: true,
                          air_gapped_mode: false, idempotency_key: nil)
        guard_tenant!(tenant_id)
        degraded = @degraded_registry.degraded?(tenant_id)

        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_client_payload(
            platform: platform,
            app_version: app_version,
            sqlcipher_enabled: sqlcipher_enabled,
            air_gapped_mode: air_gapped_mode,
            degraded: degraded,
            server_rev: 0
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
          operation: 'register_client'
        )
        build_envelope(record: record, latency_ms: latency_ms, action: 'registered')
      end

      def get_client(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Desktop client #{id} not found" unless record

        record
      end

      def list_clients(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_client(tenant_id:, actor_id:, id:, expected_version:, app_version: nil,
                        sqlcipher_enabled: nil, air_gapped_mode: nil)
        guard_tenant!(tenant_id)
        existing = get_client(tenant_id: tenant_id, id: id)
        degraded = @degraded_registry.degraded?(tenant_id)
        current = existing[:payload]

        updated_payload = build_client_payload(
          platform: current['platform'],
          app_version: app_version.nil? ? current['app_version'] : app_version,
          sqlcipher_enabled: sqlcipher_enabled.nil? ? current['sqlcipher_enabled'] : sqlcipher_enabled,
          air_gapped_mode: air_gapped_mode.nil? ? current['air_gapped_mode'] : air_gapped_mode,
          degraded: degraded,
          server_rev: current['server_rev'].to_i,
          last_delta_sha256: current['last_delta_sha256'],
          last_change_count: current['last_change_count'].to_i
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
          operation: 'update_client'
        )
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def reconcile_delta(tenant_id:, id:, client_rev:, local_changes:, actor_id: 'system')
        guard_tenant!(tenant_id)
        existing = get_client(tenant_id: tenant_id, id: id)
        degraded = @degraded_registry.degraded?(tenant_id)
        current = existing[:payload]

        c_rev = Integer(client_rev)
        raise ArgumentError, 'client_rev must be >= 0' if c_rev.negative?

        s_rev = current['server_rev'].to_i
        changes = Array(local_changes)
        delta_sha256 = compute_delta_sha256(client_rev: c_rev, server_rev: s_rev, local_changes: changes)

        if c_rev < s_rev
          return {
            conflict: true,
            server_rev: s_rev,
            client_rev: c_rev,
            delta_sha256: delta_sha256,
            sync_status: degraded ? 'local_offline_only' : 'conflict',
            degraded_mode: degraded,
            feature_id: FEATURE_ID,
            entity_key: ENTITY_KEY,
            record: existing
          }
        end

        new_rev = [c_rev, s_rev].max + 1
        sync_status = resolve_sync_status(degraded: degraded, air_gapped_mode: current['air_gapped_mode'])
        updated_payload = current.merge(
          'server_rev' => new_rev,
          'last_delta_sha256' => delta_sha256,
          'last_change_count' => changes.length,
          'sync_status' => sync_status,
          'degraded_mode' => degraded
        )

        updated, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          @repo.update_state(
            tenant_id: tenant_id,
            feature_id: FEATURE_ID,
            id: id,
            expected_version: existing[:version],
            payload: updated_payload
          )
        end
        @repo.record_usage(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          actor_id: actor_id,
          units: 1,
          operation: 'reconcile_delta'
        )
        build_envelope(record: updated, latency_ms: latency_ms, action: 'reconciled').merge(
          conflict: false,
          server_rev: new_rev,
          client_rev: c_rev,
          delta_sha256: delta_sha256,
          sync_status: sync_status,
          degraded_mode: degraded
        )
      end

      def delete_client(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Desktop client #{id} not found" unless deleted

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

      def build_client_payload(platform:, app_version:, sqlcipher_enabled:, air_gapped_mode:, degraded:,
                               server_rev:, last_delta_sha256: nil, last_change_count: 0)
        norm_platform = platform.to_s.strip.downcase
        unless ALLOWED_PLATFORMS.include?(norm_platform)
          raise ArgumentError, "Unsupported desktop platform: #{platform} (allowed: #{ALLOWED_PLATFORMS.join(', ')})"
        end

        version = app_version.to_s.strip
        raise ArgumentError, 'app_version is required' if version.empty?

        sqlcipher = sqlcipher_enabled ? true : false
        air_gapped = air_gapped_mode ? true : false
        sync_status = resolve_sync_status(degraded: degraded, air_gapped_mode: air_gapped)

        {
          'contract_version' => CONTRACT_VERSION,
          'shell' => 'tauri2',
          'platform' => norm_platform,
          'app_version' => version,
          'sqlcipher_enabled' => sqlcipher,
          'air_gapped_mode' => air_gapped,
          'server_rev' => server_rev.to_i,
          'last_delta_sha256' => last_delta_sha256,
          'last_change_count' => last_change_count.to_i,
          'sync_status' => sync_status,
          'degraded_mode' => degraded ? true : false
        }
      end

      def resolve_sync_status(degraded:, air_gapped_mode:)
        return 'local_offline_only' if degraded || air_gapped_mode

        'synced'
      end

      def compute_delta_sha256(client_rev:, server_rev:, local_changes:)
        canonical = JSON.generate(
          'client_rev' => client_rev,
          'server_rev' => server_rev,
          'local_changes' => local_changes
        )
        Chartwebprem::RuntimePrimitives.sha256_hex(canonical)
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/desktop-app',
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
