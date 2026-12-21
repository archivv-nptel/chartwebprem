# frozen_string_literal: true

require 'json'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch5
    # R21-F22: R11 CRDT Multiplayer Co-Editing & Presence
    # Deterministic LWW-Element-Map CRDT state-vector delta merge with SHA-256
    # digest, presence roster tracking, degraded-mode read-only fallback,
    # Idempotency-Key replay, optimistic locking, immutable usage ledger, and CloudEvents 1.0.
    class F22CrdtCollab
      FEATURE_ID = 'R21-F22'
      ENTITY_KEY = 'chartwebprem_collab_crdt_snapshots_f22'
      EVENT_TYPE = 'com.meridian.r21.r11_crdt_multiplayer_co_editing_presence.v1'
      CONTRACT_VERSION = 'contracts.collab.yjs.ws.v1'

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      # Deterministic LWW-Element-Map CRDT merge: strictly commutative, associative, and idempotent.
      # Higher lamport_ts wins; ties break deterministically by lexicographical editor_id.
      def merge_deltas(base_state, incoming_ops)
        merged = canonical_state(base_state || {})
        Array(incoming_ops).each do |raw_op|
          op = normalize_op!(raw_op)
          current = merged[op[:key]]
          next unless current.nil? || wins_lww?(op, current)

          merged[op[:key]] = {
            'value' => op[:value],
            'lamport_ts' => op[:lamport_ts],
            'editor_id' => op[:editor_id]
          }
        end
        canonical_state(merged)
      end

      def create_snapshot(tenant_id:, actor_id:, document_id:, initial_ops: [], active_editors: [], idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          clean_doc_id = document_id.to_s.strip
          raise Chartwebprem::RuntimePrimitives::ValidationError, 'document_id is required' if clean_doc_id.empty?

          crdt_state = merge_deltas({}, initial_ops)
          editors = normalize_editors(active_editors)
          build_snapshot_payload(
            tenant_id: tenant_id,
            document_id: clean_doc_id,
            crdt_state: crdt_state,
            active_editors: editors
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_snapshot')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_snapshot(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "CRDT snapshot #{id} not found" unless record

        record
      end

      def list_snapshots(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def apply_delta(tenant_id:, actor_id:, id:, expected_version:, ops:, active_editors: [])
        guard_tenant!(tenant_id)
        if @degraded_registry.degraded?(tenant_id)
          raise Chartwebprem::RuntimePrimitives::CircuitOpenError, 'Snapshot is read-only while tenant is in degraded mode'
        end

        existing = get_snapshot(tenant_id: tenant_id, id: id)
        old = existing[:payload]
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          crdt_state = merge_deltas(old['crdt_state'], ops)
          editors = Array(active_editors).empty? ? normalize_editors(old['active_editors']) : normalize_editors(active_editors)
          build_snapshot_payload(
            tenant_id: tenant_id,
            document_id: old['document_id'],
            crdt_state: crdt_state,
            active_editors: editors
          )
        end

        updated = @repo.update_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          id: id,
          expected_version: expected_version,
          payload: payload,
          status: existing[:status]
        )
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'apply_delta')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'delta_applied')
      end

      def update_snapshot(tenant_id:, actor_id:, id:, expected_version:, active_editors: nil, status: 'active')
        guard_tenant!(tenant_id)
        existing = get_snapshot(tenant_id: tenant_id, id: id)
        old = existing[:payload]
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          editors = active_editors.nil? ? normalize_editors(old['active_editors']) : normalize_editors(active_editors)
          build_snapshot_payload(
            tenant_id: tenant_id,
            document_id: old['document_id'],
            crdt_state: old['crdt_state'],
            active_editors: editors
          )
        end

        updated = @repo.update_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          id: id,
          expected_version: expected_version,
          payload: payload,
          status: status
        )
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_snapshot')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_snapshot(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "CRDT snapshot #{id} not found" unless deleted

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

      def normalize_op!(raw_op)
        unless raw_op.is_a?(Hash)
          raise Chartwebprem::RuntimePrimitives::ValidationError, 'Each CRDT op must be a Hash'
        end

        key = (raw_op[:key] || raw_op['key']).to_s.strip
        editor_id = (raw_op[:editor_id] || raw_op['editor_id']).to_s.strip
        raw_ts = raw_op.key?(:lamport_ts) ? raw_op[:lamport_ts] : raw_op['lamport_ts']
        value = raw_op.key?(:value) ? raw_op[:value] : raw_op['value']

        raise Chartwebprem::RuntimePrimitives::ValidationError, 'CRDT op key is required' if key.empty?
        raise Chartwebprem::RuntimePrimitives::ValidationError, 'CRDT op editor_id is required' if editor_id.empty?
        raise Chartwebprem::RuntimePrimitives::ValidationError, 'CRDT op lamport_ts is required' if raw_ts.nil?

        lamport_ts = Integer(raw_ts)
        raise Chartwebprem::RuntimePrimitives::ValidationError, 'CRDT op lamport_ts must be non-negative' if lamport_ts.negative?

        { key: key, value: value, lamport_ts: lamport_ts, editor_id: editor_id }
      rescue ArgumentError, TypeError
        raise Chartwebprem::RuntimePrimitives::ValidationError, 'CRDT op lamport_ts must be an integer'
      end

      def wins_lww?(op, current)
        cur_ts = current['lamport_ts'].to_i
        cur_editor = current['editor_id'].to_s
        return true if op[:lamport_ts] > cur_ts

        op[:lamport_ts] == cur_ts && op[:editor_id] > cur_editor
      end

      def canonical_state(state)
        state.keys.map(&:to_s).sort.each_with_object({}) do |key, acc|
          entry = state[key] || state[key.to_sym]
          next unless entry.is_a?(Hash)

          acc[key] = {
            'value' => entry.key?('value') ? entry['value'] : entry[:value],
            'lamport_ts' => (entry.key?('lamport_ts') ? entry['lamport_ts'] : entry[:lamport_ts]).to_i,
            'editor_id' => (entry.key?('editor_id') ? entry['editor_id'] : entry[:editor_id]).to_s
          }
        end
      end

      def compute_state_vector(crdt_state)
        vector = {}
        crdt_state.each_value do |entry|
          editor = entry['editor_id'].to_s
          ts = entry['lamport_ts'].to_i
          vector[editor] = ts if !vector.key?(editor) || ts > vector[editor]
        end
        vector.keys.sort.each_with_object({}) { |editor, acc| acc[editor] = vector[editor] }
      end

      def normalize_editors(editors)
        Array(editors).map { |e| e.to_s.strip }.reject(&:empty?).uniq.sort
      end

      def build_snapshot_payload(tenant_id:, document_id:, crdt_state:, active_editors:)
        canonical = canonical_state(crdt_state)
        state_vector = compute_state_vector(canonical)
        state_sha256 = Chartwebprem::RuntimePrimitives.sha256_hex(JSON.generate(canonical))
        {
          'document_id' => document_id.to_s,
          'contract_version' => CONTRACT_VERSION,
          'crdt_state' => canonical,
          'state_vector' => state_vector,
          'state_sha256' => state_sha256,
          'active_editors' => active_editors,
          'degraded_mode' => @degraded_registry.degraded?(tenant_id)
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/crdt-collab',
          subject: record[:id],
          tenant_id: record[:tenant_id],
          data: {
            action: action,
            version: record[:version],
            entity_key: ENTITY_KEY,
            state_sha256: record[:payload]['state_sha256']
          }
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
