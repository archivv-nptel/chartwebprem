class Api::V2::Chartwebprem::OperationsController < Api::V2::Chartwebprem::BaseController
  include ::Chartwebprem::RuntimePrimitives

  before_action :validate_operation
  rescue_from NotFoundError do
    head :not_found
  end
  rescue_from RateLimitError do
    response.set_header('Retry-After', '1')
    head :too_many_requests
  end
  rescue_from CircuitOpenError do
    render json: { error: 'temporarily_unavailable', fallback: 'manual' }, status: :service_unavailable
  end

  def stream
    cursor = request.headers['Last-Event-ID'].presence || '0'
    raise ValidationError unless cursor.match?(/\A\d{1,18}\z/)

    entries = repository.changes_after(cursor.to_i)
    response.set_header('X-Accel-Buffering', 'no')
    response.content_type = 'text/event-stream'
    self.response_body = entries.map do |row|
      data = row.payload.merge('operation' => row.action, 'feature' => self.class::FEATURE, 'checksum' => row.entry_hash)
      ::Chartwebprem::RuntimePrimitives.format_sse(event: 'operation.progress', data: data, id: row.sequence.to_s)
    end.presence || [": caught up\n\n"]
  end

  private

  def repository
    @repository ||= ::Chartwebprem::Persistence::DomainRepository.new(account: Current.account, user: Current.account_user.user,
                                                                      feature: self.class::FEATURE, signing_secret: signing_key)
  end

  def signing_key
    ::Chartwebprem::CompositionRoot.signing_secret!
  end

  def principal
    { tenant_id: Current.account.id.to_s, actor_id: Current.account_user.user.id }
  end

  def validate_operation
    raise ValidationError if request.query_parameters.except('account_id', 'page').any? || request.query_parameters.fetch('page', '1') != '1'
    return if request.get?

    raise ValidationError unless request.media_type == 'application/json' && request.raw_post.bytesize <= 262_144

    @data = request.request_parameters.dup
    raise ValidationError unless @data.delete('schema_version').eql?(1)
  end

  def fields(allowed, required = [])
    raise ValidationError if (@data.keys - allowed).any? || (required - @data.keys).any?
    raise ValidationError if @data.empty? || @data.values.any?(&:nil?)

    @data
  end

  def validate_text(value, max = 512)
    raise ValidationError unless value.is_a?(String) && value.present? && value.bytesize <= max && value.exclude?("\0")

    value
  end

  def key
    value = request.headers['Idempotency-Key']
    raise ValidationError unless value.is_a?(String) && value.match?(/\A[!-~]{1,128}\z/)

    value
  end

  def version
    value = @data.delete('expected_version')
    raise ValidationError unless value.is_a?(Integer) && value.positive?

    value
  end

  def record_id
    id = request.path_parameters.fetch(:id)
    raise NotFoundError unless id.match?(/\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/)

    id
  end

  def render_created(row)
    render json: row, status: row[:replayed] ? :ok : :created
  end

  def remove
    expected = version
    raise ValidationError if @data.any?

    repository.delete_state(tenant_id: Current.account.id, feature_id: self.class::FEATURE, id: record_id, expected_version: expected)
    head :no_content
  end
end
