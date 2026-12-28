class Api::V1::Widget::VoiceSessionsController < Api::V1::Widget::BaseController
  include ::Chartwebprem::RuntimePrimitives
  wrap_parameters format: []
  prepend_before_action { response.set_header('Cache-Control', 'private, no-store') }
  before_action :load_invitation

  rescue_from NotFoundError, ActiveRecord::RecordNotFound do
    head :not_found
  end
  rescue_from ConflictError do
    head :conflict
  end
  rescue_from ForbiddenError, Pundit::NotAuthorizedError do
    head :forbidden
  end
  rescue_from RateLimitError do
    head :too_many_requests
  end
  rescue_from Redis::BaseError, RedisClient::Error, CircuitOpenError, ::Chartwebprem::CompositionRoot::MissingSecret do
    head :service_unavailable
  end

  def index
    render json: @service.present(@row)
  end

  def respond_to_invitation
    data = request.request_parameters
    return head :bad_request unless data.keys.sort == %w[event expected_version mode schema_version] && data['schema_version'].eql?(1)
    return head :bad_request unless %w[accept decline stop].include?(data['event']) && data['expected_version'].is_a?(Integer)
    return head :conflict unless data['mode'] == @row[:payload]['mode']

    render json: @service.change(@row[:id], data['expected_version'], data['event'])
  end

  def join
    return head :bad_request unless request.request_parameters == { 'schema_version' => 1 }

    render json: @service.join_link(@row[:id], 'visitor')
  end

  private

  def verify_visitor!
    raise ForbiddenError unless @contact_inbox.hmac_verified? && auth_token_params[:inbox_id].to_s == @contact_inbox.inbox_id.to_s
    raise RateLimitError unless ::Chartwebprem::RuntimePrimitives::TenantRateLimiter.new.allow?(@current_account.id)
  end

  def load_invitation
    verify_visitor!
    row = lookup
    raise NotFoundError if request.path_parameters[:id] && request.path_parameters[:id] != row.id

    member = @current_account.account_users.administrator.find_by!(user_id: row.created_by)
    @service = ::Chartwebprem::VoiceSession.new(member)
    @row = @service.fetch(row.id)
  end

  def lookup
    ticket = @contact_inbox.conversations.where(account: @current_account, contact: @contact, inbox_id: @contact_inbox.inbox_id).last!
    filter = { conversation_id: ticket.id.to_s, visitor: @contact_inbox.id, contact: @contact.id }
    ::Chartwebprem::StateRecord.where(tenant_id: @current_account.id, feature_id: 'operations.R21-F06')
                               .where('payload @> ?::jsonb', filter.to_json).order(created_at: :desc).first!
  end
end
