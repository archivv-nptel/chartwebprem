# frozen_string_literal: true

# Only the control plane is shared. Persisting configuration never invokes a
# model, sends a customer message or charges a payment method.
class Api::V2::Chartwebprem::StatesController < Api::V2::Chartwebprem::BaseController
  CATALOG = JSON.parse(Rails.root.join('config/chartwebprem_features.json').read, freeze: true)
  FIELDS = %i[id feature_id entity_key payload status version created_at updated_at].freeze
  KEY = /\A[!-~]{1,128}\z/
  ENTITY = /\A[a-zA-Z0-9][a-zA-Z0-9_.-]{0,79}\z/
  MAX_BYTES = 16.kilobytes

  def catalog
    render json: { features: CATALOG }
  end

  def index
    page = request.query_parameters.fetch('page', '1')
    invalid! unless page.is_a?(String) && page.match?(/\A[1-9]\d{0,3}\z/)

    render json: { items: repository.list_states(page: page.to_i).map { |row| row.slice(*FIELDS) }, usage: repository.total_usage }
  end

  def show
    render json: repository.find_state(params[:id]).slice(*FIELDS)
  end

  def create
    body = input(%w[entity_key payload])
    key = request.headers['Idempotency-Key']
    invalid! unless key.is_a?(String) && KEY.match?(key)
    invalid! unless body['entity_key'].is_a?(String) && ENTITY.match?(body['entity_key'])

    row, status = repository.create_state(entity_key: body['entity_key'], payload: configuration(body), idempotency_key: key)
    render json: row.slice(*FIELDS), status: status
  end

  def update
    body = input(%w[expected_version payload status])
    invalid! unless %w[active degraded].include?(body['status'])

    row = repository.update_state(id: params[:id], expected_version: version(body), payload: configuration(body), status: body['status'])
    render json: row.slice(*FIELDS)
  end

  def destroy
    body = input(%w[expected_version])
    repository.delete_state(id: params[:id], expected_version: version(body))
    head :no_content
  end

  def stream
    row = repository.find_state(params[:id])
    cursor = request.headers.fetch('Last-Event-ID', '0')
    invalid! unless cursor.match?(/\A\d{1,10}\z/) && cursor.to_i <= row.version

    data = row.slice(:id, :feature_id, :status, :version)
    frame = ::Chartwebprem::RuntimePrimitives.format_sse(event: 'configuration', data: data, id: row.version) if cursor.to_i < row.version
    render body: "retry: 5000\n\n#{frame}", content_type: 'text/event-stream'
  end

  private

  def repository
    @repository ||= ::Chartwebprem::CompositionRoot.build_repository(principal: @principal, feature_id: request.path_parameters.fetch(:feature_id))
  end

  def invalid!
    raise ::Chartwebprem::RuntimePrimitives::ValidationError
  end

  def input(keys)
    invalid! unless request.media_type == 'application/json' && request.raw_post.bytesize <= MAX_BYTES

    body = request.request_parameters
    invalid! unless body.keys.sort == keys

    body
  end

  def version(body)
    number = body['expected_version']
    invalid! unless number.is_a?(Integer) && number.positive?

    number
  end

  def configuration(body)
    value = body.fetch('payload')
    invalid! unless value.is_a?(Hash) && value.present?
    validate_json!(value)
    ::Chartwebprem::Batch14::F70TroubleshooterTrees.validate!(value) if request.path_parameters[:feature_id] == 'R21-F70'

    ::Chartwebprem::RuntimePrimitives.validate_dag!(nodes: value['nodes'], edges: value['edges']) if value.key?('edges') || value.key?('nodes')
    value
  end

  # PostgreSQL jsonb rejects U+0000, including in object keys. Apply the
  # depth bound before hashing or serializing client-supplied structures.
  def validate_json!(value, depth = 0)
    invalid! if depth > 32
    case value
    when Hash
      value.each do |key, child|
        invalid! if key.include?("\0")
        validate_json!(child, depth + 1)
      end
    when Array then value.each { |child| validate_json!(child, depth + 1) }
    else validate_scalar!(value)
    end
  end

  def validate_scalar!(value)
    invalid! if value.is_a?(String) && value.include?("\0")
    invalid! if value.is_a?(Float) && !value.finite?
  end
end
