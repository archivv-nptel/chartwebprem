class Chartwebprem::PromptMeasurement
  Conflict = Chartwebprem::RuntimePrimitives::ConflictError
  FEATURE = 'R21-F66'.freeze

  def initialize(setting, receipt, ticket)
    @setting = setting
    @receipt = receipt
    @ticket = ticket
    @tenant = ticket.account_id
  end

  def record!(body)
    eligible!
    assignment = assigned_subject
    raise Conflict unless body['arm'] == assignment.assigned_arm

    @rows = Chartwebprem::PromptObservation.where(tenant_id: @tenant, assignment_id: assignment.id)
    row = @rows.lock.first
    return present!(row) if body['event'] == 'presented'

    outcome!(row, body.fetch('event'))
  end

  private

  def eligible!
    raise Conflict unless @setting.payload['enabled'] == true && @setting.version == @receipt.configuration_version
    raise Conflict unless @ticket.id == @receipt.conversation_id && @receipt.account_id == @tenant

    contact = @ticket.account.contacts.lock.find(@ticket.contact_id)
    raise Conflict if contact.blocked?
  end

  def assigned_subject
    key = Digest::SHA256.hexdigest([@tenant, @setting.id, @ticket.contact_id].to_json)
    Chartwebprem::PromptExperiment.lock.find_by!(tenant_id: @tenant, experiment_key: key, id: @receipt.result.fetch('assignment_id'))
  end

  def present!(row)
    return replay(row) if row

    raise Conflict unless @ticket.open? && !@ticket.first_reply_created_at

    observation = @rows.create!(receipt: @receipt)
    publish(observation, 'presented')
  end

  def replay(row)
    raise Conflict unless row.receipt_id == @receipt.id

    [row, :ok]
  end

  def outcome!(row, event)
    raise Conflict unless row&.receipt_id == @receipt.id
    return replay(row) if row.outcome == event

    validate_outcome!(row, event)
    row.update!(outcome: event, measured_at: Time.current)
    publish(row, event)
  end

  def validate_outcome!(row, event)
    raise Conflict if row.outcome || !@ticket.resolved?
    raise Conflict unless @ticket.status_changed_at && @ticket.status_changed_at >= row.created_at
    raise Conflict unless @ticket.first_reply_created_at.present? == (event == 'assisted')
  end

  def publish(row, event)
    payload = { 'event' => event, 'assignment_id' => row.assignment_id, 'arm' => row.assignment.assigned_arm,
                'experiment_id' => @setting.id, 'version' => @setting.version, 'observed_at' => row.updated_at.utc.iso8601(6) }
    Chartwebprem::OutboxEvent.create!(tenant_id: @tenant, feature_id: FEATURE, payload: payload,
                                      payload_sha256: Digest::SHA256.hexdigest(payload.to_json), event_type: 'com.meridian.r21.prompt_observation.v1')
    [row, :created]
  end
end
