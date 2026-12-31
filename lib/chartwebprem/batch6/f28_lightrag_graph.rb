# frozen_string_literal: true

class Chartwebprem::Batch6::F28LightragGraph
  include Chartwebprem::RuntimePrimitives

  FEATURE_ID = 'R21-F28'
  ENTITY_KEY = 'chartwebprem_graph_sync_entities_f28'
  EVENT_TYPE = 'com.meridian.r21.r42_lightrag_multi_hop_context_enrichment.v1'
  CONTRACT_VERSION = 'contracts.rag.graph.http.v1'
  MAX_EDGES = 1000
  MAX_RESULTS = 100

  def initialize(repo:, edge_policy: nil, degraded_registry: nil)
    @repo = repo
    @edge_policy = edge_policy
    @degraded_registry = degraded_registry || ->(tenant) { TenantDegradedRegistry.new.degraded?(tenant) }
  end

  def create_graph(tenant_id:, actor_id:, graph_name:, idempotency_key: nil, **graph)
    data = payload(graph_name, **graph)
    row = @repo.create_state(tenant_id: tenant_id, actor_id: actor_id, feature_id: FEATURE_ID,
                             entity_key: "#{ENTITY_KEY}:#{Digest::SHA256.hexdigest(data['graph_name'])}",
                             payload: data, idempotency_key: idempotency_key)
    envelope(row, 'created')
  end

  def get_graph(tenant_id:, id:)
    @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
  end

  def list_graphs(tenant_id:, limit: 50)
    @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
  end

  def update_graph(tenant_id:, actor_id:, id:, expected_version:, **graph)
    @repo.check_actor!(tenant_id, actor_id)
    existing = get_graph(tenant_id: tenant_id, id: id)
    name = graph.delete(:graph_name) || existing.dig(:payload, 'graph_name')
    data = payload(name, **graph)
    row = @repo.update_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id, expected_version: expected_version, payload: data)
    envelope(row, 'updated')
  end

  def delete_graph(tenant_id:, id:, expected_version: nil)
    @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id, expected_version: expected_version)
    { deleted: true, id: id.to_s, feature_id: FEATURE_ID }
  end

  def total_usage(tenant_id:)
    @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
  end

  def query_hops(tenant_id:, actor_id:, id:, seed_entity:, max_hops: 2)
    @repo.check_actor!(tenant_id, actor_id)
    row = get_graph(tenant_id: tenant_id, id: id)
    offline = @degraded_registry.call(tenant_id)
    context = { tenant_id: tenant_id, actor_id: actor_id, graph_id: row[:id] }
    results = traverse(row.dig(:payload, 'edges'), seed_entity, max_hops, offline) do |edge|
      @edge_policy&.call(**context, edge: edge) == true
    end
    results.merge(graph_id: row[:id], graph_version: row[:version])
  end

  def traverse(edges, seed, hops, offline, &)
    raise ArgumentError, 'max_hops must be between 1 and 3' unless hops.is_a?(Integer) && hops.between?(1, 3)
    raise ArgumentError, 'seed is required' if seed.blank?
    raise ArgumentError, 'graph exceeds edge limit' if edges.size > MAX_EDGES

    depth = offline ? 1 : hops
    nodes, latency = Chartwebprem::RuntimePrimitives.measure_ms { walk(edges, seed, depth, &) }
    { feature_id: FEATURE_ID, contract_version: CONTRACT_VERSION, seed_entity: seed, requested_max_hops: hops,
      effective_max_hops: depth, degraded_mode: offline, nodes: nodes.map { |node| node.except('citation') },
      citations: nodes.pluck('citation'), reachable_count: nodes.size, latency_ms: latency }
  end

  private

  def bounded_list?(items, limit)
    items.is_a?(Array) && items.size.between?(1, limit)
  end

  def validate_graph!(name, entities, edges)
    raise ArgumentError, 'graph_name is required' unless valid_label?(name)
    raise ArgumentError, 'entities must be non-empty' unless bounded_list?(entities, 2000)
    raise ArgumentError, 'invalid entity' unless entities.all? { |entity| valid_label?(entity) }
    raise ArgumentError, 'edges must be non-empty and bounded' unless bounded_list?(edges, MAX_EDGES)
  end

  def payload(name, entities:, edges:)
    validate_graph!(name, entities, edges)
    names = entities.uniq.sort
    allowed = names.to_set
    links = edges.map { |edge| normalize(edge, allowed) }.uniq.sort_by { |edge| edge.values_at('from', 'to', 'relation') }
    { 'contract_version' => CONTRACT_VERSION, 'graph_name' => name, 'entities' => names, 'edges' => links,
      'entity_count' => names.size, 'edge_count' => links.size, 'graph_digest_sha256' => Chartwebprem::RuntimePrimitives.sha256_hex([names, links]) }
  end

  def valid_label?(name)
    name.is_a?(String) && name.present? && name.bytesize <= 256 && name.strip == name
  end

  def normalize(edge, allowed)
    raise ArgumentError, 'invalid edge' unless edge.is_a?(Hash)

    link = edge.stringify_keys
    raise ArgumentError, 'invalid edge' if link.except('from', 'to', 'relation').any?
    raise ArgumentError, 'unknown entity' unless allowed.include?(link['from']) && allowed.include?(link['to'])

    link['relation'] ||= 'related_to'
    raise ArgumentError, 'invalid relation' unless valid_label?(link['relation'])

    link
  end

  def discover?(seen, link, target)
    return false if seen.include?(target) || !yield(link)

    seen.add(target)
  end

  def walk(edges, seed, depth, &)
    adjacency = edges.group_by { |edge| edge.fetch('from') }
    seen = Set.new([seed])
    queue = [[seed, 0]]
    results = []
    queue.each do |current, distance|
      next if distance >= depth

      adjacency.fetch(current, []).each do |link|
        target = link.fetch('to')
        next unless discover?(seen, link, target, &)

        results << { 'entity' => target, 'hop' => distance + 1, 'score' => 1.0 / (2**distance), 'citation' => link.slice('from', 'to', 'relation') }
        return results if results.size >= MAX_RESULTS

        queue << [target, distance + 1]
      end
    end
    results
  end

  def envelope(row, action)
    event = Chartwebprem::RuntimePrimitives.cloud_event(type: EVENT_TYPE, source: '/api/v2/chartwebprem/lightrag-graph',
                                                        subject: row[:id], tenant_id: row[:tenant_id],
                                                        data: { action: action, version: row[:version], contract_version: CONTRACT_VERSION })
    { feature_id: FEATURE_ID, contract_version: CONTRACT_VERSION, entity_key: ENTITY_KEY, record: row, event: event }
  end
end
