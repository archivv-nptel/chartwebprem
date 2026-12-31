# frozen_string_literal: true

# Only the provider signature authenticates this endpoint. No cookie, API token
# or dashboard session may substitute for a valid signed provider request.
class Api::V2::Chartwebprem::EmailRepliesController < ActionController::API
  include ::Chartwebprem::RuntimePrimitives
  wrap_parameters format: []

  def create
    response.set_header('Cache-Control', 'private, no-store')
    validate_request!

    inbox = ::Chartwebprem::R25Inbox.new(JSON.parse(request.raw_post))
    result = inbox.receive(request.path_parameters.fetch(:channel), request.headers['X-R25-Timestamp'],
                           request.headers['X-R25-Signature'], request.raw_post)
    render json: result, status: :ok
  end

  private

  def validate_request!
    raise ValidationError if request.query_string.present? || request.media_type != 'application/json' || request.raw_post.bytesize > 65_536
  end

  rescue_from JSON::ParserError, ValidationError, ActionDispatch::Http::Parameters::ParseError do
    head :bad_request
  end
  rescue_from ActiveRecord::RecordNotFound, NotFoundError, Pundit::NotAuthorizedError do
    head :not_found
  end
  rescue_from ConflictError, ActiveRecord::RecordNotUnique do
    head :conflict
  end
  rescue_from RateLimitError do
    response.set_header('Retry-After', '1')
    head :too_many_requests
  end
  rescue_from CircuitOpenError, Redis::BaseError, RedisClient::Error, ConnectionPool::TimeoutError,
              ::Chartwebprem::CompositionRoot::MissingSecret, ::Chartwebprem::AuditSigner::InvalidKeyring do
    head :service_unavailable
  end
end
