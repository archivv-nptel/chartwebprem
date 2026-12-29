# The R38 catalog is deployed by the operator. A caller can select a tool
# but cannot supply a schema, endpoint, price or approval requirement.
class Chartwebprem::McpCatalog
  include Chartwebprem::RuntimePrimitives

  class Unavailable < StandardError; end
  class BadOutput < StandardError; end

  def initialize(tenant)
    catalog = JSON.parse(ENV.fetch('CHARTWEBPREM_MCP_CATALOG', '{}'))
    raise Unavailable unless catalog.is_a?(Hash)

    @tools = catalog.fetch(tenant.to_s, {})
    raise Unavailable unless @tools.is_a?(Hash) && @tools.size <= 100

    @tools.each { |name, spec| check_tool(name, spec) }
  rescue JSON::ParserError
    raise Unavailable
  end

  def list
    @tools.map { |name, spec| spec.merge('name' => name) }
  end

  def fetch(name, version)
    tool = @tools.fetch(name) { raise NotFoundError }
    raise ConflictError unless tool.fetch('version').eql?(version)

    tool.merge('name' => name)
  end

  def validate!(spec, arguments)
    raise ValidationError unless arguments.is_a?(Hash) && arguments.to_json.bytesize <= 16_384
    raise ValidationError unless JSONSchemer.schema(spec.fetch('inputSchema')).valid?(arguments)
  end

  def output!(spec, output)
    raise BadOutput unless output.is_a?(Hash) && output.to_json.bytesize <= 16_384
    raise BadOutput unless JSONSchemer.schema(spec.fetch('outputSchema')).valid?(output)

    output
  end

  private

  def check_tool(name, spec)
    raise Unavailable unless name.match?(/\A[a-zA-Z][a-zA-Z0-9._-]{0,63}\z/)
    raise Unavailable unless spec.is_a?(Hash) && spec.keys.sort == %w[inputSchema mutating outputSchema version]
    raise Unavailable unless [true, false].include?(spec['mutating']) && valid_version?(spec['version'])

    %w[inputSchema outputSchema].each { |key| check_schema(spec[key], 0) }
  end

  def valid_version?(number)
    number.is_a?(Integer) && number.positive?
  end

  def check_schema(schema, depth)
    raise Unavailable unless schema.is_a?(Hash) && depth <= 8
    raise Unavailable if depth.zero? && schema['type'] != 'object'

    check_type(schema, depth)
  end

  def check_type(schema, depth)
    case schema['type']
    when 'object' then check_object(schema, depth)
    when 'array' then check_array(schema, depth)
    when 'string', 'integer', 'number', 'boolean' then check_scalar(schema)
    else raise Unavailable
    end
  end

  def check_object(schema, depth)
    raise Unavailable unless schema.keys.sort == %w[additionalProperties properties required type] && schema['additionalProperties'] == false

    fields = schema.fetch('properties')
    required = schema.fetch('required')
    raise Unavailable unless fields.is_a?(Hash) && required.is_a?(Array) && (required - fields.keys).empty?

    fields.each_value { |child| check_schema(child, depth + 1) }
  end

  def check_array(schema, depth)
    raise Unavailable unless schema.keys.sort == %w[items maxItems type]
    raise Unavailable unless schema['maxItems'].is_a?(Integer) && schema['maxItems'].between?(1, 256)

    check_schema(schema['items'], depth + 1)
  end

  def check_scalar(schema)
    allowed = { 'string' => %w[minLength maxLength], 'number' => %w[minimum maximum], 'integer' => %w[minimum maximum] }
    bounds = allowed.fetch(schema['type'], [])
    raise Unavailable if (schema.keys - %w[type enum] - bounds).any?
    raise Unavailable unless schema.slice(*bounds).values.all?(Numeric)
    raise Unavailable if schema.key?('enum') && !schema['enum'].is_a?(Array)
  end
end
