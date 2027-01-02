class Chartwebprem::BreachWatchJob < ApplicationJob
  self.enqueue_after_transaction_commit = true
  queue_as :default

  # Recover committed timers after a queue restart. A row lock in the
  # consumer arbitrates between the original timer and any recovery job.
  def perform(account_id = nil, id = nil)
    return recover_due unless id

    record = Chartwebprem::OperationReceipt.find_by(account_id: account_id, feature_id: 'R21-F54', id: id)
    return unless record

    record.account.with_lock do
      record.lock!
      data = record.result
      next unless data['status'] == 'scheduled' && Time.current >= Time.iso8601(data.fetch('check_at'))

      decision = evaluate(record, data)
      record.update!(result: data.merge(decision))
    end
  end

  private

  def recover_due
    Chartwebprem::OperationReceipt.where(feature_id: 'R21-F54')
                                  .where("result->>'status' = 'scheduled' AND result->>'check_at' <= ?", Time.current.utc.iso8601(6))
                                  .find_each(batch_size: 250) { |row| self.class.perform_later(row.account_id, row.id) }
  end

  def evaluate(record, data)
    return cancelled unless active?(record)

    ticket = record.account.conversations.lock.find_by(id: record.conversation_id)
    deadline = Time.iso8601(data.fetch('deadline'))
    return cancelled unless ticket&.open? && ticket.first_reply_created_at.nil? && Time.current < deadline

    assess_backlog(record, ticket, data, deadline)
  end

  def assess_backlog(record, ticket, data, deadline)
    manager = record.account.account_users.administrator.lock.find_by(user_id: data.fetch('manager_id'))
    return cancelled unless manager

    backlog = record.account.conversations.open.where(inbox_id: ticket.inbox_id, first_reply_created_at: nil).count
    return reschedule(deadline) if backlog < data.fetch('backlog_threshold')

    notify_after_commit(manager, record)
    { 'status' => 'alerted', 'alerted_at' => Time.current.utc.iso8601(6), 'backlog' => backlog }
  end

  def cancelled
    { 'status' => 'cancelled' }
  end

  def reschedule(deadline)
    return { 'status' => 'below_threshold' } if 1.minute.from_now >= deadline

    { 'status' => 'scheduled', 'check_at' => (1.minute.from_now).utc.iso8601(6) }
  end

  def active?(record)
    record.account.active? && record.account_user.administrator? && record.account_user.account_id == record.account_id &&
      Chartwebprem::StateRecord.lock.find_by(tenant_id: record.account_id, feature_id: record.feature_id, status: 'active',
                                             id: record.configuration_id, version: record.configuration_version).present?
  end

  # The message is an invalidation only. Only the live authorized REST read
  # returns ticket details. A dropped socket can always reload the receipt.
  def notify_after_commit(manager, record)
    ActiveRecord.after_all_transactions_commit do
      if AccountUser.administrator.exists?(id: manager.id, account_id: record.account_id)
        ActionCable.server.broadcast(manager.user.pubsub_token, { event: 'chartwebprem.sla_risk',
                                                                  data: { account_id: record.account_id,
                                                                          configuration_id: record.configuration_id } })
      end
    end
  end
end
