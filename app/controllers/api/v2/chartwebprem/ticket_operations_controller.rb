class Api::V2::Chartwebprem::TicketOperationsController < Api::V2::Chartwebprem::BaseController
  def create
    body = validated_input
    record, status = Chartwebprem::OperationReceipt.transaction { perform_operation(body) }
    render json: record.slice(:id, :feature_id, :configuration_version, :result, :created_at), status: status
  end

  private

  def validated_input
    body = request.request_parameters
    valid = request.media_type == 'application/json' && request.raw_post.bytesize <= 1.kilobyte &&
            body.keys.sort == %w[conversation_id expected_version] &&
            body.values.all? { |v| v.is_a?(Integer) && v.between?(1, 2_147_483_647) }
    raise ::Chartwebprem::RuntimePrimitives::ValidationError unless valid

    body
  end

  def active_configuration(account, version)
    config = ::Chartwebprem::StateRecord.lock.find_by!(tenant_id: account.id, feature_id: self.class::OPERATION::FEATURE,
                                                       id: request.path_parameters.fetch(:id))
    raise ::Chartwebprem::RuntimePrimitives::ConflictError unless config.status == 'active' && config.version == version

    config
  end

  def perform_operation(body)
    account = Current.account
    member = account.account_users.lock.find(Current.account_user.id)
    config = active_configuration(account, body['expected_version'])

    ticket = account.conversations.lock.find_by!(display_id: body['conversation_id'])
    authorize ticket, :show?
    self.class::OPERATION.new(ticket: ticket, configuration: config, member: member).execute!(request.headers['Idempotency-Key'])
  end
end
