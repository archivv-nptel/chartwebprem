# frozen_string_literal: true

class Api::V2::Chartwebprem::EmailEdgeController < Api::V2::Chartwebprem::OperationsController
  FEATURE = ::Chartwebprem::Batch6::F26EmailEdge::FEATURE_ID

  rescue_from CircuitOpenError do
    render json: { code: 'OWN18_PROVIDER_UNAVAILABLE', retryable: true, fallback: 'manual', degraded_fallback_used: true,
                   correlation_id: request.request_id }, status: :service_unavailable
  end

  def index
    render json: { items: service.list }, status: :ok
  end

  def show
    render json: service.show(record_id), status: :ok
  end

  def create
    required = %w[conversation_id message_text]
    input = fields(required, required)
    text = validate_text(input['message_text'], 32_768)
    render_created(service.enqueue(input['conversation_id'], text, key))
  end

  def update
    expected = version
    raise ValidationError unless @data == { 'action_type' => 'retry' }

    render json: service.retry_delivery(record_id, expected), status: :accepted
  end

  private

  def service
    ::Chartwebprem::CompositionRoot.build_email_edge(repo: repository, account: Current.account, user: Current.account_user.user)
  end
end
