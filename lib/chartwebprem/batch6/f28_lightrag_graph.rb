# frozen_string_literal: true

require 'json'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch6
    # R21-F28: R42 LightRAG Multi-Hop Context Enrichment
    # Incremental entity/edge graph CRUD with optimistic locking, deterministic multi-hop BFS traversal
    # with exponential hop-decay scoring, per-tenant degraded-mode 1-hop capping, immutable usage ledger,
    # idempotency replay, and CloudEvents 1.0 envelopes.
    class F28LightragGraph
      FEATURE_ID = 'R21-F28'
      ENTITY_KEY = 'chartwebprem_graph_sync_entities_f28'
      EVENT_TYPE = 'com.meridian.r21.r42_lightrag_multi_hop_context_enrichment.v1'
      CONTRACT_VERSION = 'contracts.rag.graph.http.v1'
      MAX_ALLOWED_HOPS = 3

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_graph(tenant_id:, actor_id:, graph_name:, entities:, edges:, idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_graph_payload(graph_name: graph_name, entities: entities, edges: edges)
        end

        record = @repo.create_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          entity_key: ENTITY_KEY,
          payload: payload,
          actor_id: actor_id,
          idempotency_key: idempotency_key
        )
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_graph')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_graph(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Graph #{id} not found" unless record

        record
      end

      def list_graphs(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_graph(tenant_id:, actor_id:, id:, expected_version:, entities:, edges:, graph_name: nil)
        guard_tenant!(tenant_id)
        existing = get_graph(tenant_id: tenant_id, id: id)
        resolved_name = graph_name.to_s.strip.empty? ? existing[:payload]['graph_name'] : graph_name

        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_graph_payload(graph_name: resolved_name, entities: entities, edges: edges)
        end

        updated = @repo.update_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          id: id,
          expected_version: expected_version,
          payload: payload
        )
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_graph')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_graph(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Graph #{id} not found" unless deleted

        { deleted: true, id: id.to_s, feature_id: FEATURE_ID }
      end

      def query_hops(tenant_id:, id:, seed_entity:, max_hops: 2)
        guard_tenant!(tenant_id)
        hops = validate_max_hops!(max_hops)
        seed = seed_entity.to_s.strip
        raise ArgumentError, 'seed_entity is required' if seed.empty?

        record = get_graph(tenant_id: tenant_id, id: id)
        degraded = @degraded_registry.degraded?(tenant_id)
        effective_hops = degraded ? 1 : hops

        nodes, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          traverse_bfs(
            edges: record[:payload]['edges'],
            seed: seed,
            max_hops: effective_hops
          )
        end

        {
          feature_id: FEATURE_ID,
          contract_version: CONTRACT_VERSION,
          graph_id: record[:id],
          graph_version: record[:version],
          seed_entity: seed,
          requested_max_hops: hops,
          effective_max_hops: effective_hops,
          degraded_mode: degraded,
          nodes: nodes,
          reachable_count: nodes.length,
          latency_ms: latency_ms
        }
      end

      def total_usage(tenant_id:)
        @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
      end

      private

      def guard_tenant!(tenant_id)
        raise Chartwebprem::RuntimePrimitives::RateLimitError, 'Rate limit exceeded' unless @rate_limiter.allow?(tenant_id)
        raise Chartwebprem::RuntimePrimitives::CircuitOpenError, 'Circuit breaker open' if @circuit_breaker.open?(tenant_id)
      end

      def validate_max_hops!(max_hops)
        raise ArgumentError, "max_hops must be an integer between 1 and #{MAX_ALLOWED_HOPS}" unless max_hops.is_a?(Integer)

        unless max_hops.between?(1, MAX_ALLOWED_HOPS)
          raise ArgumentError, "max_hops must be between 1 and #{MAX_ALLOWED_HOPS}"
        end

        max_hops
      end

      def build_graph_payload(graph_name:, entities:, edges:)
        clean_name = graph_name.to_s.strip
        raise ArgumentError, 'graph_name is required' if clean_name.empty?

        clean_entities = normalize_entities!(entities)
        clean_edges = normalize_edges!(edges, clean_entities)

        {
          'contract_version' => CONTRACT_VERSION,
          'graph_name' => clean_name,
          'entities' => clean_entities,
          'edges' => clean_edges,
          'entity_count' => clean_entities.length,
          'edge_count' => clean_edges.length,
          'graph_digest_sha256' => Chartwebprem::RuntimePrimitives.sha256_hex(
            JSON.generate(entities: clean_entities, edges: clean_edges)
          )
        }
      end

      def normalize_entities!(entities)
        list = Array(entities).map { |e| e.to_s.strip }.reject(&:empty?).uniq.sort
        raise ArgumentError, 'entities must be non-empty' if list.empty?

        list
      end

      def normalize_edges!(edges, valid_entities)
        raw_edges = Array(edges)
        raise ArgumentError, 'edges must be non-empty' if raw_edges.empty?

        entity_index = valid_entities.each_with_object({}) { |name, h| h[name] = true }
        normalized = raw_edges.map do |edge|
          raise ArgumentError, 'each edge must be a Hash' unless edge.is_a?(Hash)

          from = (edge[:from] || edge['from']).to_s.strip
          to = (edge[:to] || edge['to']).to_s.strip
          relation = (edge[:relation] || edge['relation'] || 'related_to').to_s.strip
          raise ArgumentError, 'edge from and to are required' if from.empty? || to.empty?
          raise ArgumentError, "edge references unknown entity: #{from}->#{to}" unless entity_index[from] && entity_index[to]

          { 'from' => from, 'to' => to, 'relation' => relation.empty? ? 'related_to' : relation }
        end

        normalized.uniq.sort_by { |e| [e['from'], e['to'], e['relation']] }
      end

      def traverse_bfs(edges:, seed:, max_hops:)
        adj = Hash.new { |h, k| h[k] = [] }
        Array(edges).each do |edge|
          adj[edge['from'].to_s] << edge['to'].to_s
        end
        adj.each_value(&:sort!)

        visited = { seed => 0 }
        queue = [[seed, 0]]
        results = []

        until queue.empty?
          current, depth = queue.shift
          next if depth >= max_hops

          adj[current].each do |neighbor|
            next if visited.key?(neighbor)

            next_hop = depth + 1
            visited[neighbor] = next_hop
            results << {
              'entity' => neighbor,
              'hop' => next_hop,
              'score' => (1.0 / (2**(next_hop - 1))).round(4)
            }
            queue << [neighbor, next_hop]
          end
        end

        results
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/lightrag-graph',
          subject: record[:id],
          tenant_id: record[:tenant_id],
          data: {
            action: action,
            version: record[:version],
            entity_key: ENTITY_KEY,
            contract_version: CONTRACT_VERSION
          }
        )
        {
          feature_id: FEATURE_ID,
          contract_version: CONTRACT_VERSION,
          entity_key: ENTITY_KEY,
          record: record,
          event: event,
          latency_ms: latency_ms
        }
      end
    end
  end
end
