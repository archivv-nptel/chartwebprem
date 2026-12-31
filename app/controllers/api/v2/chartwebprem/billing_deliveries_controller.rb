# Machine-only delivery endpoints. A session or access token cannot submit a
# metering event or a plan change. Resolve the account from the verified body.
class Api::V2::Chartwebprem::BillingDeliveriesController < ActionController::API
  include ::Chartwebprem::RuntimePrimitives
  wrap_parameters format: []
  prepend_before_action :validate_envelope

  rescue_from ValidationError do
    head :bad_request
  end
  rescue_from ForbiddenError do
    head :forbidden
  end
  rescue_from NotFoundError do
    head :not_found
  end
  rescue_from ConflictError do
    head :conflict
  end
  rescue_from RateLimitError do
    response.set_header('Retry-After', '1')
    head :too_many_requests
  end
  rescue_from CircuitOpenError, ::Chartwebprem::CompositionRoot::MissingSecret, ::Chartwebprem::AuditSigner::InvalidKeyring,
              Redis::BaseError, RedisClient::Error, ConnectionPool::TimeoutError, ActiveRecord::ConnectionTimeoutError do
    render json: { code: 'OWN14_PROVIDER_UNAVAILABLE', retryable: true, degraded_fallback_used: false, correlation_id: request.request_id },
           status: :service_unavailable
  end

  def stripe
    event = delivery.stripe(request.raw_post, request.headers['Stripe-Signature'])
    return head :no_content unless event

    accept(event)
  end

  def telemetry
    accept(delivery.telemetry(request.raw_post, request.headers['X-R07-Timestamp'], request.headers['X-R07-Signature']))
  end

  private

  def validate_envelope
    response.set_header('Cache-Control', 'private, no-store')
    raise ValidationError unless request.query_string.empty? && request.media_type == 'application/json'
    raise ValidationError unless request.raw_post.bytesize.between?(1, 262_144)
  end

  def delivery
    @delivery ||= ::Chartwebprem::BillingDelivery.new
  end

  def accept(event)
    result = ::Chartwebprem::BillingInbox.new.accept(event)
    render json: result, status: result[:replayed] ? :ok : :created
  end
end
