class Api::V2::Chartwebprem::VoiceEscalationController < Api::V2::Chartwebprem::OperationsController
  FEATURE = 'R21-F06'.freeze

  rescue_from ForbiddenError do
    head :forbidden
  end
  rescue_from ActiveRecord::RecordNotFound do
    head :not_found
  end

  def index
    render json: provider.page(request.path_parameters[:cursor])
  end

  def show
    render json: session_service.present(session_service.fetch(record_id))
  end

  def create
    attrs = fields(%w[conversation_id mode], %w[conversation_id mode])
    display = attrs['conversation_id']
    raise ValidationError unless display.is_a?(Integer) && display.between?(1, 2_147_483_647)

    ticket = Current.account.conversations.find_by!(display_id: display)
    authorize ticket, :show?
    render_created(session_service.request(ticket, attrs['mode'], key))
  end

  def current
    id = request.path_parameters.fetch(:display)
    raise NotFoundError unless id.match?(/\A[1-9]\d{0,9}\z/)

    ticket = Current.account.conversations.find_by!(display_id: id)
    authorize ticket, :show?
    row = session_service.current(ticket)
    raise NotFoundError unless row

    render json: session_service.present(session_service.fetch(row[:id]))
  end

  def roster
    names = %w[inbox_id eligible observed_at]
    render_created(provider.roster(fields(names, names), key))
  end

  def callback
    expected = version
    attrs = fields(%w[event room], %w[event room])
    render json: provider.callback(record_id, expected, attrs['event'], attrs['room'])
  end

  def stop
    expected = version
    raise ValidationError if @data.any?

    render json: session_service.change(record_id, expected, 'stop')
  end

  def join
    raise ValidationError if @data.any?

    render json: session_service.join_link(record_id, 'host')
  end

  def exchange
    token = validate_text(fields(%w[token], %w[token]).fetch('token'), 2048)
    render json: provider.exchange(token)
  end

  private

  def session_service
    @session_service ||= ::Chartwebprem::VoiceSession.new(Current.account_user)
  end

  def provider
    ::Chartwebprem::VoiceProvider.new(Current.account_user, repository)
  end
end
