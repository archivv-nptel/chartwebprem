class Chartwebprem::RebacPreview
  GROUPS = %w[group team].freeze

  def initialize(rows)
    @edges = rows.filter_map { |row| row[:payload]['tuple'] if row[:status] == 'active' }.group_by { |tuple| tuple['subject'] }
  end

  def check(tuple)
    queue = [[tuple['subject'], 0]]
    seen = Set.new
    until queue.empty?
      subject, depth = queue.shift
      next unless seen.add?(subject)

      edges = @edges.fetch(subject, [])
      return match(depth) if edges.any? { |edge| edge.except('subject') == tuple.except('subject') }

      queue.concat(memberships(edges, depth)) if depth < 16
    end
    { allowed: false, direct: false, reason: 'no_matching_tuple' }
  end

  private

  def match(depth)
    { allowed: true, direct: depth.zero?, depth: depth, reason: depth.zero? ? 'direct_tuple_match' : 'transitive_tuple_match' }
  end

  def memberships(edges, depth)
    edges.filter_map do |edge|
      next unless edge['relation'] == 'member' && GROUPS.include?(edge['object_type'])

      ["#{edge['object_type']}:#{edge['object_id']}", depth + 1]
    end
  end
end
