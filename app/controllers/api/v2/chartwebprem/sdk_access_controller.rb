class Api::V2::Chartwebprem::SdkAccessController < ActionController::API
  include ::Chartwebprem::RuntimePrimitives

  before_action { response.set_header('Cache-Control', 'private, no-store') }

  rescue_from ForbiddenError, Pundit::NotAuthorizedError do
    head :forbidden
  end
  rescue_from AuthorizationError do
    head :unauthorized
  end
  rescue_from ValidationError, JSON::ParserError do
    head :bad_request
  end
  rescue_from ActiveRecord::RecordNotFound do
    head :not_found
  end
  rescue_from ConflictError, ActiveRecord::RecordInvalid do
    head :conflict
  end
  rescue_from RateLimitError do
    response.set_header('Retry-After', '1')
    head :too_many_requests
  end
  rescue_from CircuitOpenError, Redis::BaseError, RedisClient::Error, ::Chartwebprem::CompositionRoot::MissingSecret,
              ActiveRecord::ConnectionNotEstablished, ActiveRecord::ConnectionTimeoutError, ConnectionPool::TimeoutError do
    render json: { code: 'SDK_UNAVAILABLE', retryable: true, degraded_fallback_used: true, correlation_id: request.request_id },
           status: :service_unavailable
  end

  def contract
    render json: ::Chartwebprem::SdkGateway::SCHEMA
  end

  def invoke
    raise ValidationError unless request.media_type == 'application/json' && request.raw_post.bytesize <= 4096 && request.query_parameters.empty?

    data = JSON.parse(request.raw_post, max_nesting: 4)
    gateway = ::Chartwebprem::SdkGateway.new
    render json: gateway.call(request.path_parameters.fetch(:operation), request.authorization, data)
  end
end
