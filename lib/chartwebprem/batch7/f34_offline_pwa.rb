# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch7
    # R21-F34: Offline-First Responsive PWA & Push Alerts
    # Monotonic sync cursor progression, client_op_id mutation deduplication,
    # Lighthouse PWA SLA tracking, and per-tenant degraded read_only_cache fallback.
    class F34OfflinePwa
      FEATURE_ID = 'R21-F34'
      ENTITY_KEY = 'chartwebprem_mobile_sync_cursors_f34'
      EVENT_TYPE = 'com.meridian.r21.offline_first_responsive_pwa_push_alerts.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      MIN_LIGHTHOUSE_PWA_SCORE = 95

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      # Deduplicates offline mutations by client_op_id and advances cursor_seq monotonically.
      def reconcile_mutations(existing_ops:, incoming_ops:)
        merged = Array(existing_ops).map { |op| normalize_op(op) }
        seen_ids = merged.each_with_object({}) { |op, h| h[op['client_op_id']] = true }
        cursor_seq = merged.map { |op| op['cursor_seq'].to_i }.max || 0
        applied_count = 0
        deduplicated_count = 0

        Array(incoming_ops).each do |raw_op|
          op = normalize_op(raw_op)
          op_id = op['client_op_id']
          if seen_ids.key?(op_id)
            deduplicated_count += 1
            next
          end

          cursor_seq += 1
          op['cursor_seq'] = cursor_seq
          merged << op
          seen_ids[op_id] = true
          applied_count += 1
        end

        {
          ops: merged,
          applied_count: applied_count,
          deduplicated_count: deduplicated_count,
          cursor_seq: cursor_seq
        }
      end

      def create_cursor(tenant_id:, actor_id:, device_id:, lighthouse_pwa_score: 100, pending_ops: [], push_enabled: true, idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_cursor_payload(
            tenant_id: tenant_id,
            device_id: device_id,
            lighthouse_pwa_score: lighthouse_pwa_score,
            pending_ops: pending_ops,
            push_enabled: push_enabled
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_cursor')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_cursor(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Sync cursor #{id} not found" unless record

        record
      end

      def list_cursors(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_cursor(tenant_id:, actor_id:, id:, expected_version:, incoming_ops: [], lighthouse_pwa_score: nil, push_enabled: nil)
        guard_tenant!(tenant_id)
        existing = get_cursor(tenant_id: tenant_id, id: id)
        current_payload = existing[:payload]

        reconciled = reconcile_mutations(existing_ops: current_payload['ops'], incoming_ops: incoming_ops)
        score = lighthouse_pwa_score.nil? ? current_payload['lighthouse_pwa_score'] : validate_score!(lighthouse_pwa_score)
        push = push_enabled.nil? ? current_payload['push_enabled'] : (push_enabled ? true : false)
        degraded = @degraded_registry.degraded?(tenant_id)

        updated_payload = current_payload.merge(
          'cursor_seq' => [current_payload['cursor_seq'].to_i, reconciled[:cursor_seq]].max,
          'ops' => reconciled[:ops],
          'applied_count' => reconciled[:applied_count],
          'deduplicated_count' => reconciled[:deduplicated_count],
          'lighthouse_pwa_score' => score,
          'sla_met' => score >= MIN_LIGHTHOUSE_PWA_SCORE,
          'push_enabled' => push,
          'sync_mode' => degraded ? 'read_only_cache' : 'bidirectional',
          'degraded_mode' => degraded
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_cursor')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_cursor(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Sync cursor #{id} not found" unless deleted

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

      def build_cursor_payload(tenant_id:, device_id:, lighthouse_pwa_score:, pending_ops:, push_enabled:)
        clean_device = device_id.to_s.strip
        raise ArgumentError, 'device_id is required' if clean_device.empty?

        score = validate_score!(lighthouse_pwa_score)
        reconciled = reconcile_mutations(existing_ops: [], incoming_ops: pending_ops)
        degraded = @degraded_registry.degraded?(tenant_id)

        {
          'contract_version' => CONTRACT_VERSION,
          'device_id' => clean_device,
          'cursor_seq' => reconciled[:cursor_seq],
          'ops' => reconciled[:ops],
          'applied_count' => reconciled[:applied_count],
          'deduplicated_count' => reconciled[:deduplicated_count],
          'lighthouse_pwa_score' => score,
          'sla_met' => score >= MIN_LIGHTHOUSE_PWA_SCORE,
          'push_enabled' => push_enabled ? true : false,
          'sync_mode' => degraded ? 'read_only_cache' : 'bidirectional',
          'degraded_mode' => degraded
        }
      end

      def validate_score!(score)
        raise ArgumentError, 'lighthouse_pwa_score must be a number between 0 and 100' unless score.is_a?(Numeric)

        numeric = score.to_f
        raise ArgumentError, "lighthouse_pwa_score out of range: #{score}" if numeric.negative? || numeric > 100.0

        numeric == numeric.to_i ? numeric.to_i : numeric
      end

      def normalize_op(raw_op)
        raise ArgumentError, 'Mutation op must be a Hash' unless raw_op.is_a?(Hash)

        op_id = (raw_op['client_op_id'] || raw_op[:client_op_id]).to_s.strip
        raise ArgumentError, 'client_op_id is required' if op_id.empty?

        normalized = raw_op.each_with_object({}) { |(k, v), h| h[k.to_s] = v }
        normalized['client_op_id'] = op_id
        normalized
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/offline-pwa',
          subject: record[:id],
          tenant_id: record[:tenant_id],
          data: { action: action, version: record[:version], entity_key: ENTITY_KEY, cursor_seq: record[:payload]['cursor_seq'] }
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
