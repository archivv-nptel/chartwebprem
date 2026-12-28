module RelationshipAuthorization
  extend ActiveSupport::Concern

  included do
    rescue_from ::Chartwebprem::RuntimePrimitives::ForbiddenError do
      head :forbidden
    end
    rescue_from ::Chartwebprem::RuntimePrimitives::RateLimitError do
      response.set_header('Retry-After', '1')
      head :too_many_requests
    end
    rescue_from ::Chartwebprem::AuthzedClient::Unavailable do
      render json: { code: 'OWN19_PROVIDER_UNAVAILABLE', correlation_id: request.request_id, retryable: true,
                     degraded_fallback_used: false }, status: :service_unavailable
    end
  end

  private

  def authorize_relationship!(resource, permission = nil)
    account = resource.is_a?(Account) ? resource : Current.account
    return unless ::Chartwebprem::RelationshipGuard.enabled?(account)

    response.set_header('Cache-Control', 'private, no-store')
    permission ||= request.get? || request.head? ? 'read' : 'write'
    ::Chartwebprem::RelationshipGuard.new(account, @current_account_user).authorize!(resource, permission)
  end
end
