class Core::Ts::CopilotSidecarSchema
  class InvalidRequest < StandardError; end

  VERSION = 'internal.core.v1'.freeze
  TASKS = %w[summarize reply_suggestion].freeze
  KEY_FORMAT = /\A[!-~]{1,128}\z/
  MAX_DISPLAY_ID = (2**31) - 1

  def self.compile!(input, key)
    raise InvalidRequest unless KEY_FORMAT.match?(key)
    raise InvalidRequest unless input.size == 3 && input.keys.sort == %w[conversation_id tasks version] && input['version'] == VERSION

    display_id = input['conversation_id']
    raise InvalidRequest unless display_id.is_a?(Integer) && display_id.between?(1, MAX_DISPLAY_ID)

    { 'version' => VERSION, 'conversation_id' => display_id, 'steps' => new(input['tasks']).steps }
  end

  def initialize(tasks)
    raise InvalidRequest unless tasks.is_a?(Hash) && tasks.size.between?(1, TASKS.size)
    raise InvalidRequest unless (tasks.keys - TASKS).empty?

    @tasks = tasks
  end

  # Topological order with a stable tie-breaker, independent of JSON key order.
  def steps
    @tasks.each_value { |dependencies| validate_dependencies!(dependencies) }
    ordered = []
    candidates = TASKS & @tasks.keys
    until ordered.size == @tasks.size
      task = (candidates - ordered).find { |name| (@tasks.fetch(name) - ordered).empty? }
      raise InvalidRequest unless task

      ordered << task
    end
    ordered.map { |name| [name, @tasks.fetch(name).sort] }
  end

  private

  def validate_dependencies!(dependencies)
    raise InvalidRequest unless dependencies.is_a?(Array) && dependencies.size < @tasks.size
    raise InvalidRequest unless dependencies.uniq == dependencies && (dependencies - @tasks.keys).empty?
  end
end
