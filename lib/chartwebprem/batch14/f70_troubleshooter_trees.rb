class Chartwebprem::Batch14::F70TroubleshooterTrees
  Invalid = Chartwebprem::RuntimePrimitives::ValidationError
  ID = /\A[a-z][a-z0-9_-]{0,39}\z/

  def self.validate!(payload)
    raise Invalid unless payload.is_a?(Hash) && payload.keys.sort == %w[publish start steps]
    raise Invalid unless [true, false].include?(payload['publish'])

    new(payload).validate!
  end

  def initialize(payload)
    @steps = payload['steps']
    @start = payload['start']
  end

  def validate!
    raise Invalid unless @steps.is_a?(Hash) && @steps.size.between?(1, 64) && @steps.key?(@start)

    edges = @steps.flat_map { |id, step| validate_step(id, step) }
    Chartwebprem::Workflow.validate_dag!(nodes: @steps.keys, edges: edges)
    roots = @steps.keys - edges.map(&:last)
    raise Invalid unless roots == [@start]

    { start: @start, steps: @steps }
  end

  private

  def validate_step(id, step)
    raise Invalid unless id.is_a?(String) && id.match?(ID) && step.is_a?(Hash)
    raise Invalid unless text?(step['text'], 500)
    return [] if terminal?(step)

    validate_choices(id, step)
  end

  def terminal?(step)
    step.keys.sort == %w[outcome text] && %w[solved agent].include?(step['outcome'])
  end

  def validate_choices(id, step)
    raise Invalid unless step.keys.sort == %w[choices text]

    choices = step['choices']
    raise Invalid unless choices.is_a?(Hash) && choices.size.between?(1, 8)

    choices.map do |label, target|
      raise Invalid unless text?(label, 80) && target.is_a?(String)

      [id, target]
    end
  end

  def text?(value, limit)
    value.is_a?(String) && value.strip.present? && value.bytesize <= limit && !value.include?("\u0000")
  end
end
