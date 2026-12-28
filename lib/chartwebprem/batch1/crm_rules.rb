module Chartwebprem::Batch1::CrmRules
  private

  def validate_rules!(rules)
    return { 'nodes' => [], 'edges' => [], 'order' => [] } if rules == {} || rules == { 'nodes' => [], 'edges' => [], 'order' => [] }
    raise Chartwebprem::RuntimePrimitives::ValidationError unless rules.is_a?(Hash)

    raw = rules.stringify_keys
    check_arrays!(raw)
    nodes = raw.fetch('nodes').map { |node| normalize_node(node) }
    edges = raw.fetch('edges').map { |edge| normalize_edge(edge) }
    node_ids = nodes.pluck('id')
    order = Chartwebprem::RuntimePrimitives.validate_dag!(nodes: node_ids, edges: edges)
    { 'nodes' => nodes, 'edges' => edges, 'order' => order }
  end

  def check_arrays!(raw)
    raise Chartwebprem::RuntimePrimitives::ValidationError unless (raw.keys - %w[nodes edges order]).empty?
    raise Chartwebprem::RuntimePrimitives::ValidationError unless raw['nodes'].is_a?(Array) && raw['edges'].is_a?(Array)
  end

  def normalize_node(node)
    raw = node.is_a?(Hash) ? node.stringify_keys : {}
    action = (raw['action'] || raw[:action]).to_s.downcase
    unless self.class::ALLOWED_RULE_ACTIONS.include?(action)
      raise Chartwebprem::RuntimePrimitives::ValidationError,
            "Unsupported rule action: #{action}"
    end

    {
      'id' => (raw['id'] || raw[:id]).to_s,
      'action' => action,
      'condition_key' => raw['condition_key'],
      'condition_equals' => raw['condition_equals'],
      'value' => raw['value']
    }
  end

  def normalize_edge(edge)
    raw = edge.is_a?(Hash) ? edge : {}
    { 'from' => (raw['from'] || raw[:from]).to_s, 'to' => (raw['to'] || raw[:to]).to_s }
  end

  def run_dag_evaluation(rules, context)
    ctx = stringify_keys(context)
    by_id = rules['nodes'].index_by { |node| node['id'] }
    matched = rules['order'].filter_map { |node_id| evaluate_node(by_id[node_id], ctx) }
    { evaluation_order: rules['order'], matched_rules: matched, decision: decision(rules, matched) }
  end

  def decision(rules, matched)
    allow_required = rules['nodes'].any? { |node| node['action'] == 'allow' }
    allow_missing = allow_required && matched.none? { |node| node['action'] == 'allow' }
    allow_missing || matched.any? { |rule| rule['action'] == 'deny' } ? 'deny' : 'allow'
  end

  def evaluate_node(node, ctx)
    return nil unless node

    cond_key = node['condition_key']
    return node if cond_key.nil? || cond_key.to_s.empty?
    return node if ctx.key?(cond_key.to_s) && ctx[cond_key.to_s] == node['condition_equals']

    nil
  end
end
