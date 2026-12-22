# frozen_string_literal: true

require 'json'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch1
    # R21-F01: TS AI Agent Co-Pilot Sidecar
    # Deterministic state-machine compiler with bounded-complexity AST/DAG cycle validation
    # (Kahn's topological sort), idempotent checkpointing, SSE progress stream, SLA P95 < 180ms.
    class F01CopilotSidecar
      FEATURE_ID = 'R21-F01'
      ENTITY_KEY = 'chartwebprem_core_f01_state_f01'
      EVENT_TYPE = 'com.meridian.r21.ts_ai_agent_co_pilot_sidecar.v1'
      MAX_NODES = 64
      MAX_EDGES = 256

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_workflow(tenant_id:, actor_id:, name:, nodes:, edges:, idempotency_key: nil)
        guard_tenant!(tenant_id)
        compiled, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          compile_state_machine(name: name, nodes: nodes, edges: edges)
        end

        record = @repo.create_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          entity_key: ENTITY_KEY,
          payload: compiled,
          actor_id: actor_id,
          idempotency_key: idempotency_key
        )
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'compile')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_workflow(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Workflow #{id} not found" unless record

        record
      end

      def list_workflows(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_workflow(tenant_id:, actor_id:, id:, expected_version:, name:, nodes:, edges:)
        guard_tenant!(tenant_id)
        compiled, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          compile_state_machine(name: name, nodes: nodes, edges: edges)
        end

        updated = @repo.update_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          id: id,
          expected_version: expected_version,
          payload: compiled
        )
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_workflow(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Workflow #{id} not found" unless deleted

        { deleted: true, id: id.to_s, feature_id: FEATURE_ID }
      end

      def checkpoint_stream(tenant_id:, id:)
        record = get_workflow(tenant_id: tenant_id, id: id)
        order = record[:payload]['execution_order'] || record[:payload][:execution_order] || []
        frames = order.each_with_index.map do |node_id, idx|
          Chartwebprem::RuntimePrimitives.format_sse(
            event: 'copilot.checkpoint',
            id: "#{record[:id]}-#{idx}",
            data: { workflow_id: record[:id], step: idx + 1, total: order.length, node_id: node_id, status: 'checkpointed' }
          )
        end
        frames.join
      end

      def total_usage(tenant_id:)
        @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
      end

      private

      def guard_tenant!(tenant_id)
        raise Chartwebprem::RuntimePrimitives::RateLimitError, 'Rate limit exceeded' unless @rate_limiter.allow?(tenant_id)
        raise Chartwebprem::RuntimePrimitives::CircuitOpenError, 'Circuit breaker open' if @circuit_breaker.open?(tenant_id)
      end

      def compile_state_machine(name:, nodes:, edges:)
        clean_name = name.to_s.strip
        raise ArgumentError, 'Workflow name is required' if clean_name.empty?
        raise ArgumentError, 'nodes must be a non-empty Array' unless nodes.is_a?(Array) && !nodes.empty?
        raise ArgumentError, 'edges must be an Array' unless edges.is_a?(Array)
        raise ArgumentError, "Exceeded MAX_NODES (#{MAX_NODES})" if nodes.length > MAX_NODES
        raise ArgumentError, "Exceeded MAX_EDGES (#{MAX_EDGES})" if edges.length > MAX_EDGES

        order = Chartwebprem::RuntimePrimitives.validate_dag!(nodes: nodes, edges: edges)
        checksum = Chartwebprem::RuntimePrimitives.sha256_hex(JSON.generate({ name: clean_name, nodes: nodes, edges: edges }))
        {
          'name' => clean_name,
          'nodes' => nodes,
          'edges' => edges,
          'execution_order' => order,
          'ast_sha256' => checksum,
          'degraded_mode' => false
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/copilot',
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
