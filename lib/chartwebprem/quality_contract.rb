# Compatibility of the dashboard's versioned bulk conversation request.
# Only a bounded subset of OpenAPI request schemas is accepted. No remote
# references or user-provided fixture URLs are resolved.
class Chartwebprem::QualityContract
  include Chartwebprem::RuntimePrimitives
  DIRECTORY = Rails.root.join('config/chartwebprem_contracts')
  PATH = '/api/v1/accounts/{account_id}/bulk_actions'.freeze
  TYPES = %w[string boolean integer number object array].freeze

  def self.read(name)
    JSON.parse(DIRECTORY.join("bulk_actions.#{name}.json").read)
  end

  def self.operation
    read('openapi').fetch('paths').fetch(PATH).fetch('post')
  end

  def self.schema
    operation.fetch('requestBody').fetch('content').fetch('application/json').fetch('schema')
  end

  def self.pact
    read('pact').fetch('interactions').first
  end

  def compare(candidate)
    raise ValidationError unless candidate.is_a?(Hash) && candidate.to_json.bytesize <= 16_384

    validate_schema(candidate, 0)
    @changes = []
    compare_node(self.class.read('v1'), candidate, '$')
    check_consumer(candidate)
    @changes
  end

  private

  def validate_schema(node, depth)
    raise ValidationError unless node.is_a?(Hash) && depth <= 8 && TYPES.include?(node['type'])

    case node['type']
    when 'array'
      raise ValidationError unless node.keys.sort == %w[items type]

      validate_schema(node['items'], depth + 1)
    when 'object' then validate_object(node, depth)
    else validate_scalar(node)
    end
  end

  def validate_object(node, depth)
    raise ValidationError if (node.keys - %w[type properties required]).any?

    properties = node['properties']
    required = node.fetch('required', [])
    raise ValidationError unless properties.is_a?(Hash) && required.is_a?(Array) && (required - properties.keys).empty?

    properties.each do |name, spec|
      raise ValidationError unless name.match?(/\A[A-Za-z][a-zA-Z0-9_]{0,63}\z/)

      validate_schema(spec, depth + 1)
    end
  end

  def validate_scalar(node)
    raise ValidationError if (node.keys - %w[type enum]).any?
    return unless node.key?('enum')

    values = node.fetch('enum')
    raise ValidationError unless values.is_a?(Array) && values.present? && values.uniq == values

    validate_enum(values, node.slice('type'))
  end

  def validate_enum(values, type)
    validator = JSONSchemer.schema(type)
    raise ValidationError unless values.all? { |value| validator.valid?(value) }
  end

  def compare_node(old, current, path)
    return change(path, 'removed_field') unless current
    return change(path, 'type_changed') unless old['type'] == current['type']

    case old['type']
    when 'object' then compare_properties(old, current, path)
    when 'array' then compare_node(old['items'], current['items'], "#{path}[]")
    else
      change(path, 'enum_narrowed') if restricted?(old, current)
    end
  end

  def restricted?(old, current)
    current['enum'] && (!old['enum'] || (old['enum'] - current['enum']).any?)
  end

  def compare_properties(old, current, path)
    (current.fetch('required', []) - old.fetch('required', [])).each { |key| change("#{path}.#{key}", 'new_required_field') }
    old.fetch('properties').each do |key, spec|
      compare_node(spec, current.fetch('properties')[key], "#{path}.#{key}")
    end
  end

  def check_consumer(candidate)
    interaction = self.class.pact
    request = interaction.fetch('request')
    route = self.class::PATH.sub('{account_id}', '1')
    change('$', 'route_changed') unless request['path'] == route && request['method'] == 'POST'
    change('$', 'status_removed') unless self.class.operation.fetch('responses').key?(interaction.dig('response', 'status').to_s)
    change('$', 'consumer_rejected') unless JSONSchemer.schema(candidate).valid?(request.fetch('body'))
  end

  def change(path, kind)
    @changes << { 'path' => path, 'kind' => kind }
  end
end
