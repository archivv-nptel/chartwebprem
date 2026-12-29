# frozen_string_literal: true

class Chartwebprem::Workflow
  include Chartwebprem::RuntimePrimitives

  def self.validate_graph_size!(nodes, edges)
    check_nodes!(nodes)
    raise ValidationError unless edges.is_a?(Array) && edges.size <= 512
  end

  def self.check_nodes!(nodes)
    raise ValidationError unless nodes.is_a?(Array) && nodes.size.between?(1, 128) && nodes.uniq == nodes
    raise ValidationError unless nodes.all? { |node| node.is_a?(String) && node.present? }
  end

  def self.validate_dag!(nodes:, edges:)
    validate_graph_size!(nodes, edges)
    adjacency = nodes.index_with { [] }
    incoming = nodes.index_with(0)
    edges.each do |edge|
      from, to = endpoints(edge)
      raise ValidationError unless adjacency.key?(from) && adjacency.key?(to)
      raise ValidationError if adjacency[from].include?(to)

      adjacency[from] << to
      incoming[to] += 1
    end
    topological_order(adjacency, incoming)
  end

  def self.endpoints(edge)
    return edge if edge.is_a?(Array) && edge.size == 2
    return edge.stringify_keys.values_at('from', 'to') if edge.is_a?(Hash) && edge.size == 2

    raise ValidationError
  end

  def self.topological_order(adjacency, incoming)
    order = incoming.select { |_, count| count.zero? }.keys
    order.each do |node|
      adjacency[node].each do |child|
        incoming[child] -= 1
        order << child if incoming[child].zero?
      end
    end
    raise ValidationError, 'Cycle detected in workflow DAG' unless order.size == adjacency.size

    order
  end
  private_class_method :topological_order, :endpoints, :validate_graph_size!, :check_nodes!
end
