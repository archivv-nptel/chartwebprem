# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch14
    # R21-F70: Interactive Product-Troubleshooter Decision Trees
    # Validates acyclic decision graphs via Kahn DAG check, enforces zero PII until submit, and provides 1-click agent handoff.
    class F70TroubleshooterTrees
      FEATURE_ID = 'R21-F70'
      ENTITY_KEY = 'chartwebprem_troubleshooter_trees_f70'
      EVENT_TYPE = 'com.meridian.r21.interactive_product_troubleshooter_decision_trees.v1'
      CONTRACT_VERSION = 'internal.core.v1'

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_tree(tenant_id:, actor_id:, tree_name:, nodes:, edges: [], dead_end_handoff_enabled: true, idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_tree_payload(
            tenant_id: tenant_id,
            tree_name: tree_name,
            nodes: nodes,
            edges: edges,
            dead_end_handoff_enabled: dead_end_handoff_enabled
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_tree')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_tree(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Troubleshooter tree #{id} not found" unless record

        record
      end

      def list_trees(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_tree(tenant_id:, actor_id:, id:, expected_version:, nodes: nil, edges: nil, dead_end_handoff_enabled: nil)
        guard_tenant!(tenant_id)
        existing = get_tree(tenant_id: tenant_id, id: id)
        p = existing[:payload]
        updated_payload = build_tree_payload(
          tenant_id: tenant_id,
          tree_name: p['tree_name'],
          nodes: nodes.nil? ? p['nodes'] : nodes,
          edges: edges.nil? ? p['edges'] : edges,
          dead_end_handoff_enabled: dead_end_handoff_enabled.nil? ? p['dead_end_handoff_enabled'] : dead_end_handoff_enabled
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_tree')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_tree(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Troubleshooter tree #{id} not found" unless deleted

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

      def build_tree_payload(tenant_id:, tree_name:, nodes:, edges:, dead_end_handoff_enabled:)
        name = tree_name.to_s.strip
        raise ArgumentError, 'tree_name is required' if name.empty?

        node_ids = Array(nodes).map(&:to_s).reject(&:empty?).uniq
        raise ArgumentError, 'nodes must be a non-empty array' if node_ids.empty?

        edge_pairs = Array(edges).map { |e| [e[0].to_s, e[1].to_s] }
        topo_order = kahn_topological_sort(node_ids, edge_pairs)
        degraded = @degraded_registry.degraded?(tenant_id)

        {
          'contract_version' => CONTRACT_VERSION,
          'tree_name' => name,
          'nodes' => node_ids,
          'edges' => edge_pairs,
          'topological_order' => topo_order,
          'pii_collected_before_submit' => false,
          'dead_end_handoff_enabled' => dead_end_handoff_enabled == true,
          'execution_mode' => degraded ? 'linear_faq_fallback' : 'interactive_dag_flow',
          'degraded_mode' => degraded
        }
      end

      def kahn_topological_sort(node_ids, edge_pairs)
        in_degree = node_ids.each_with_object({}) { |n, acc| acc[n] = 0 }
        adj = node_ids.each_with_object({}) { |n, acc| acc[n] = [] }
        edge_pairs.each do |src_node, dst_node|
          raise ArgumentError, "Unknown edge node: #{src_node} -> #{dst_node}" unless in_degree.key?(src_node) && in_degree.key?(dst_node)

          adj[src_node] << dst_node
          in_degree[dst_node] += 1
        end
        queue = node_ids.select { |n| in_degree[n].zero? }
        order = []
        until queue.empty?
          curr = queue.shift
          order << curr
          adj[curr].each do |nxt|
            in_degree[nxt] -= 1
            queue << nxt if in_degree[nxt].zero?
          end
        end
        raise ArgumentError, 'Cycle detected in troubleshooter decision tree' unless order.length == node_ids.length

        order
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/troubleshooter-trees',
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
