# Price and capability metadata comes exclusively from deployment configuration.
class Chartwebprem::RouterCatalog
  include Chartwebprem::RuntimePrimitives
  class Unavailable < StandardError; end

  def initialize(account_id)
    raw = JSON.parse(ENV.fetch('CHARTWEBPREM_R38_CATALOG'))
    @settings = raw.fetch(account_id.to_s)
    @models = @settings.fetch('models')
    validate_catalog!
  rescue KeyError, JSON::ParserError, NoMethodError, TypeError
    raise Unavailable
  end

  def details
    { models: @models, max_cost_per_1k: @settings['max_cost_per_1k'] }
  end

  def policy(data)
    raise ValidationError unless data.keys.sort == %w[dlp_mode max_cost_per_1k max_latency_ms min_quality models name]
    raise ValidationError unless data['name'].is_a?(String) && data['name'].match?(/\A[a-zA-Z0-9 _-]{1,64}\z/)
    raise ValidationError unless %w[redact block].include?(data['dlp_mode'])

    check_thresholds!(data)
    data.except('models').symbolize_keys.merge(candidates: resolve(data['models']))
  end

  def check_thresholds!(data)
    raise ValidationError unless metric?(data['max_cost_per_1k'], @settings.fetch('max_cost_per_1k'))
    raise ValidationError unless metric?(data['max_latency_ms'], 30_000) && metric?(data['min_quality'], 1)
  end

  def current!(row)
    data = row.fetch(:payload)
    raise NotFoundError unless data['kind'] == 'route_policy'
    raise ConflictError unless data['candidates'] == resolve(data['candidates'].pluck('id'))
    raise ConflictError if data['max_cost_per_1k'] > @settings.fetch('max_cost_per_1k')

    row
  end

  private

  def resolve(ids)
    raise ValidationError unless ids.is_a?(Array) && ids.length.between?(1, @models.size) && ids.uniq == ids

    ids.map { |id| @models.find { |model| model['id'] == id } || raise(ValidationError) }
  end

  def validate_catalog!
    raise Unavailable unless metric?(@settings.fetch('max_cost_per_1k'), 1_000_000)
    raise Unavailable unless @models.is_a?(Array) && @models.length.between?(1, 32) && @models.all? { |model| valid?(model) }
    raise Unavailable unless @models.pluck('id').uniq.size == @models.size
  end

  def valid?(model)
    return false unless model.is_a?(Hash) && model.keys.sort == %w[cost_per_1k id latency_ms quality_score]
    return false unless model['id'].is_a?(String) && model['id'].match?(%r{\A[a-zA-Z0-9][a-zA-Z0-9_.:/-]{0,95}\z})

    metric?(model['cost_per_1k'], @settings.fetch('max_cost_per_1k')) &&
      metric?(model['latency_ms'], 30_000) && metric?(model['quality_score'], 1)
  end

  def metric?(value, ceiling)
    value.is_a?(Numeric) && value.finite? && value.between?(0, ceiling)
  end
end
