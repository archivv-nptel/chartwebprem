module Chartwebprem::ModelSelection
  include Chartwebprem::RuntimePrimitives

  private

  def normalize_candidates(candidates)
    raise ValidationError unless candidates.is_a?(Array) && candidates.length.between?(1, 32)

    rows = candidates.map { |item| candidate(item) }
    raise ValidationError unless rows.pluck('id').uniq.length == rows.size

    rows
  end

  def candidate(item)
    raise ValidationError unless item.is_a?(Hash)

    row = item.stringify_keys
    raise ValidationError unless row['id'].is_a?(String) && row['id'].present?

    { 'id' => row['id'], 'cost_per_1k' => metric(row['cost_per_1k']), 'latency_ms' => metric(row['latency_ms']),
      'quality_score' => metric(row['quality_score'], 1) }
  end

  def metric(number, limit = 1_000_000)
    raise ValidationError unless number.is_a?(Numeric) && number.finite? && number.between?(0, limit)

    number.to_f
  end

  def select_route(candidates:, max_cost_per_1k:, max_latency_ms:, min_quality:, degraded:)
    compliant = allowed_models(candidates, max_cost_per_1k, max_latency_ms, min_quality)
    raise ValidationError, 'No candidate model satisfies tenant constraints' if compliant.empty?

    frontier = compute_pareto_frontier(compliant)
    selected = degraded ? fastest(frontier) : pick_optimal_from_frontier(frontier)
    { selected: selected, pareto_frontier: frontier, eliminated: compliant - frontier }
  end

  def allowed_models(candidates, max_cost_per_1k, max_latency_ms, min_quality)
    candidates.select do |model|
      model['cost_per_1k'] <= (max_cost_per_1k || Float::INFINITY) && model['latency_ms'] <= (max_latency_ms || Float::INFINITY) &&
        model['quality_score'] >= (min_quality || 0)
    end
  end

  def fastest(models)
    models.min_by { |row| [row['latency_ms'], row['cost_per_1k'], -row['quality_score'], row['id']] }
  end

  def compute_pareto_frontier(candidates)
    candidates.reject do |candidate|
      candidates.any? { |other| dominates?(other, candidate) }
    end
  end

  def dominates?(other, candidate)
    return false if other['id'] == candidate['id']

    no_worse = other['cost_per_1k'] <= candidate['cost_per_1k'] &&
               other['latency_ms'] <= candidate['latency_ms'] &&
               other['quality_score'] >= candidate['quality_score']
    strictly_better = other['cost_per_1k'] < candidate['cost_per_1k'] ||
                      other['latency_ms'] < candidate['latency_ms'] ||
                      other['quality_score'] > candidate['quality_score']
    no_worse && strictly_better
  end

  def pick_optimal_from_frontier(frontier)
    bounds = %w[cost_per_1k latency_ms quality_score].index_with { |key| frontier.pluck(key).minmax }
    frontier.sort_by { |row| row['id'] }.max_by do |row|
      quality = normalize_max(row['quality_score'], *bounds['quality_score'])
      cost = normalize_min(row['cost_per_1k'], *bounds['cost_per_1k'])
      speed = normalize_min(row['latency_ms'], *bounds['latency_ms'])
      [(0.55 * quality) + (0.25 * cost) + (0.20 * speed), quality, cost, speed]
    end
  end

  def normalize_min(value, min_val, max_val)
    return 1.0 if (max_val - min_val).zero?

    (max_val - value) / (max_val - min_val)
  end

  def normalize_max(value, min_val, max_val)
    return 1.0 if (max_val - min_val).zero?

    (value - min_val) / (max_val - min_val)
  end
end
