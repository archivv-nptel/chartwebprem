class Api::V2::Chartwebprem::CsatNpsHandoffController < Api::V2::Chartwebprem::OperationsController
  INVITATION = ::Chartwebprem::SurveyInvitation
  FEATURE = INVITATION::FEATURE

  rescue_from ActiveRecord::RecordNotFound do
    head :not_found
  end
  rescue_from ::Chartwebprem::SurveyPublisher::Unavailable do
    head :service_unavailable
  end

  def show
    display = request.path_parameters.fetch(:display)
    raise NotFoundError unless display.match?(/\A[1-9]\d{0,9}\z/)

    ticket = Current.account.conversations.find_by!(display_id: display)
    authorize ticket, :show?
    invitation = INVITATION.new(ticket)
    render json: invitation.details(invitation.event)
  end

  def receive
    return head :forbidden unless Current.account_user.user_id.to_s == ENV['CHARTWEBPREM_R22_SURVEY_USER_ID']

    return head :forbidden unless authentic?

    score = fields(%w[score], %w[score]).fetch('score')
    raise ValidationError unless key == record_id

    Current.account.with_lock do
      row = invitation
      row.with_lock { render_created(record_result(row, score)) }
    end
  end

  def retry_delivery
    raise ValidationError if @data.any?

    row = invitation
    row.with_lock do
      raise ConflictError unless row.status == 'failed' && owner(row).deliverable?(row)

      row.update!(status: 'pending', attempts: 0)
    end
    ::Chartwebprem::SurveyInvitationJob.perform_later(row.id)
    head :accepted
  end

  private

  def authentic?
    timestamp = request.headers['X-Survey-Timestamp'].to_s
    secret = ENV['CHARTWEBPREM_R22_SURVEY_SECRET'].to_s
    return false unless secret.bytesize >= 32 && timestamp.match?(/\A[0-9]{10}\z/) && (timestamp.to_i - Time.current.to_i).abs <= 300

    message = [timestamp, Current.account.id, record_id, request.raw_post].join('.')
    expected = ::Chartwebprem::RuntimePrimitives.hmac_sha256(secret, message)
    ActiveSupport::SecurityUtils.secure_compare(expected, request.headers['X-Survey-Signature'].to_s)
  end

  def invitation
    INVITATION.events.where(tenant_id: Current.account.id).find(record_id)
  end

  def owner(row)
    ticket = Current.account.conversations.find(row.payload.fetch('ticket'))
    authorize ticket, :show?
    INVITATION.new(ticket)
  end

  def validate_score!(row, score)
    raise ConflictError unless %w[delivered answered].include?(row.status) && owner(row).owned?(row)
    raise ConflictError unless INVITATION.enabled?(Current.account.id)

    type = row.payload.fetch('survey_type')
    range = type == 'csat' ? (1..5) : (0..10)
    raise ValidationError unless score.is_a?(Integer) && range.cover?(score)

    type
  end

  def record_result(row, score)
    type = validate_score!(row, score)
    service = INVITATION::SERVICE.new(repo: repository)
    result = service.create_handoff(**principal, survey_type: type, score: score, conversation_id: row.payload['ticket'],
                                                 target: row.id, idempotency_key: row.id)
    row.update!(status: 'answered') unless result[:record][:replayed]
    result[:record].slice(:id, :version, :replayed)
  end
end
