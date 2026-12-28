class Api::V1::Widget::SurveyInvitationsController < Api::V1::Widget::BaseController
  include ::Chartwebprem::RuntimePrimitives
  INVITATION = ::Chartwebprem::SurveyInvitation
  wrap_parameters format: []
  prepend_before_action { response.set_header('Cache-Control', 'private, no-store') }
  before_action :check_scope

  rescue_from ForbiddenError, NotFoundError, ActiveRecord::RecordNotFound do
    head :not_found
  end
  rescue_from ConflictError do
    head :conflict
  end
  rescue_from ValidationError do
    head :bad_request
  end
  rescue_from ::Chartwebprem::SurveyPublisher::Unavailable, ::Chartwebprem::CompositionRoot::MissingSecret, Redis::BaseError, RedisClient::Error do
    head :service_unavailable
  end

  def show
    row = invitation.event
    data = row ? invitation.details(row) : { status: 'available' }
    render json: data.merge(conversation_id: ticket.display_id)
  end

  def create
    return head :bad_request unless request.media_type == 'application/json' && request.raw_post.bytesize <= 1024

    data = survey_params

    details = invitation.choose!(data['survey_type'], data['accepted'], request.headers['Idempotency-Key'])
    ::Chartwebprem::SurveyInvitationJob.perform_later(details[:id]) if details[:status] == 'pending' && !details[:replayed]
    render json: details, status: details[:replayed] ? :ok : :created
  end

  private

  def survey_params
    data = request.request_parameters
    raise ValidationError unless data.keys.sort == %w[accepted conversation_id schema_version survey_type] && data['schema_version'].eql?(1)

    raise ConflictError unless data.fetch('conversation_id').eql?(ticket.display_id)

    data
  end

  def check_scope
    raise ForbiddenError unless INVITATION.enabled?(@current_account.id) && @contact_inbox.hmac_verified?
    raise ForbiddenError unless auth_token_params[:inbox_id].to_s == @contact_inbox.inbox_id.to_s && !@web_widget.inbox.csat_survey_enabled?
    return if ::Chartwebprem::RuntimePrimitives::TenantRateLimiter.new.allow?(@current_account.id)

    head :too_many_requests
  end

  def ticket
    @ticket ||= @contact_inbox.conversations.where(account: @current_account, inbox: @web_widget.inbox, contact: @contact).last!
  end

  def invitation
    @invitation ||= INVITATION.new(ticket)
  end
end
