class Api::V2::Chartwebprem::PredictiveSlaSwarmController < Api::V2::Chartwebprem::TicketOperationsController
  OPERATION = ::Chartwebprem::Batch11::F54PredictiveSlaSwarm

  def alerts
    rows = visible.where("result->>'status' = 'alerted' AND result->>'deadline' > ?", Time.current.utc.iso8601(6))
                  .where(conversation_id: Current.account.conversations.open.where(first_reply_created_at: nil).select(:id))
                  .order(Arel.sql("result->>'deadline' ASC"), :id).limit(51).includes(:conversation).to_a
    render json: { alerts: rows.first(50).map { |row| alert(row) }, more: rows.size > 50 }
  end

  def acknowledge
    Current.account.with_lock do
      member = Current.account.account_users.administrator.lock.find(Current.account_user.id)
      row = visible(lock: true).lock.find(params[:receipt_id])
      acknowledge_once(row, member)
      render json: row.result.slice('status', 'acknowledged_at')
    end
  end

  private

  def acknowledge_once(row, member)
    return if row.result['status'] == 'acknowledged'

    validate_alert!(row)
    data = row.result.merge('status' => 'acknowledged', 'acknowledged_by' => member.user_id, 'acknowledged_at' => Time.current.utc.iso8601(6))
    row.update!(result: data)
  end

  def validate_alert!(row)
    ticket = Current.account.conversations.lock.find(row.conversation_id)
    authorize ticket, :show?
    valid = row.result['status'] == 'alerted' && ticket.open? && !ticket.first_reply_created_at &&
            Time.current < Time.iso8601(row.result.fetch('deadline'))
    raise ::Chartwebprem::RuntimePrimitives::ConflictError unless valid
  end

  def visible(lock: false)
    settings = ::Chartwebprem::StateRecord.where(tenant_id: Current.account.id, status: 'active', feature_id: OPERATION::FEATURE)
    policy = settings.lock(lock).find(params[:id])
    raise ActiveRecord::RecordNotFound unless policy.payload['manager_id'] == Current.account_user.user_id

    ::Chartwebprem::OperationReceipt.where(account_id: Current.account.id, feature_id: OPERATION::FEATURE,
                                           configuration_id: policy.id, configuration_version: policy.version)
                                    .where("result->>'manager_id' = ?", Current.account_user.user_id.to_s)
  end

  def alert(row)
    authorize row.conversation, :show?
    { id: row.id, conversation_id: row.conversation.display_id, deadline: row.result['deadline'], backlog: row.result['backlog'] }
  end
end
