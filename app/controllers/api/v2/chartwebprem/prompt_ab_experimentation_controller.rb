class Api::V2::Chartwebprem::PromptAbExperimentationController < Api::V2::Chartwebprem::TicketOperationsController
  OPERATION = ::Chartwebprem::Batch14::F66PromptAbExperimentation

  def observe
    body = observation_body
    source = body['event'] == 'presented' ? 'R16' : 'R07'
    return head :forbidden unless authenticate_by_access_token? && ENV["CHARTWEBPREM_#{source}_PROMPT_USER_ID"] == Current.account_user.user_id.to_s

    row, status = Current.account.with_lock { measure(body) }
    render json: row.slice(:id, :assignment_id, :created_at, :outcome, :measured_at), status: status
  end

  private

  def observation_body
    data = request.request_parameters
    raise ::Chartwebprem::RuntimePrimitives::ValidationError unless request.media_type == 'application/json' && request.raw_post.bytesize <= 1024

    validate_observation!(data)
    data
  end

  def validate_observation!(data)
    valid = data.keys.sort == %w[arm event expected_version] && %w[control treatment].include?(data['arm']) &&
            %w[presented assisted deflected].include?(data['event']) && data['expected_version'].is_a?(Integer) && data['expected_version'].positive?
    raise ::Chartwebprem::RuntimePrimitives::ValidationError unless valid
  end

  def measure(body)
    account = Current.account
    raise Pundit::NotAuthorizedError unless account.account_users.lock.find(Current.account_user.id).administrator?

    setting = active_configuration(account, body['expected_version'])
    receipt = ::Chartwebprem::OperationReceipt.lock.find_by!(account_id: account.id, configuration_id: setting.id, feature_id: OPERATION::FEATURE,
                                                             id: request.path_parameters.fetch(:receipt_id))
    ticket = account.conversations.lock.find(receipt.conversation_id)
    authorize ticket, :show?
    ::Chartwebprem::PromptMeasurement.new(setting, receipt, ticket).record!(body)
  end
end
