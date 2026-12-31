# frozen_string_literal: true

class Api::V2::Chartwebprem::BaseController < Api::V1::Accounts::BaseController
  wrap_parameters format: []
  prepend_before_action :prevent_caching
  before_action :authorize_configuration
  before_action :check_capacity

  rescue_from ::Chartwebprem::RuntimePrimitives::ValidationError do
    render json: { error: 'invalid_request' }, status: :bad_request
  end

  rescue_from ActiveRecord::RecordNotUnique, ::Chartwebprem::RuntimePrimitives::ConflictError do
    render json: { error: 'state_conflict' }, status: :conflict
  end

  rescue_from ::Chartwebprem::CompositionRoot::MissingSecret, ::Chartwebprem::AuditSigner::InvalidKeyring, Redis::BaseError, RedisClient::Error,
              ConnectionPool::TimeoutError, ActiveRecord::ConnectionTimeoutError do
    render json: { error: 'configuration_unavailable', correlation_id: request.request_id }, status: :service_unavailable
  end

  private

  def prevent_caching
    response.set_header('Cache-Control', 'private, no-store')
    response.set_header('Pragma', 'no-cache')
  end

  def current_account
    id = Rack::Utils.parse_query(request.query_string)['account_id']
    raise ::Chartwebprem::RuntimePrimitives::ValidationError unless id.is_a?(String) && id.match?(/\A[1-9]\d{0,9}\z/) && id == params[:account_id]

    super
  end

  def configuration_permission
    'admin'
  end

  def authorize_configuration
    ::Chartwebprem::CompositionRoot.signing_secret!
    guard = ::Chartwebprem::CompositionRoot.build_auth_guard(account: Current.account)
    result = guard.authorize_member(headers: request.headers, membership: Current.account_user, required_permission: configuration_permission)
    return render json: { error: result.error_code }, status: result.status unless result.ok

    @principal = result.principal
  end

  def check_capacity
    return if ::Chartwebprem::RuntimePrimitives::TenantRateLimiter.new.allow?(@principal.tenant_id)

    response.set_header('Retry-After', '1')
    render json: { error: 'rate_limited' }, status: :too_many_requests
  end
end
