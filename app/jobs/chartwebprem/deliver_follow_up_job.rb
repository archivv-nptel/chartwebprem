class Chartwebprem::DeliverFollowUpJob < ApplicationJob
  self.enqueue_after_transaction_commit = true
  queue_as :default

  def perform(account_id = nil, receipt_id = nil)
    return recover_due unless receipt_id

    account = Account.find_by(id: account_id)
    return unless account

    account.with_lock do
      record = Chartwebprem::OperationReceipt.lock.find_by(account_id: account_id, feature_id: 'R21-F46', id: receipt_id)
      next unless deliverable?(record)

      deliver(record)
    end
  end

  private

  def recover_due
    rows = Chartwebprem::OperationReceipt.where(feature_id: 'R21-F46').where("result->>'due_at' <= ?", Time.current.utc.iso8601(6))
    rows.where("result->>'status' = 'scheduled'").find_each { |row| Chartwebprem::FollowUpCheckJob.perform_later(row.account_id, row.id) }
    rows.where("result->>'status' = 'awaiting_delivery' AND result->>'delivery' = 'widget'").find_each do |row|
      self.class.perform_later(row.account_id, row.id)
    end
  end

  def deliverable?(record)
    record && record.result['status'] == 'awaiting_delivery' && record.result['delivery'] == 'widget' &&
      Time.current >= Time.iso8601(record.result.fetch('due_at'))
  end

  def deliver(record)
    event = Chartwebprem::OutboxEvent.lock.find_by!(id: record.result.fetch('event_id'), tenant_id: record.account_id, feature_id: record.feature_id,
                                                    event_type: 'com.meridian.r21.follow_up.requested.v1', status: 'pending')
    raise Chartwebprem::RuntimePrimitives::ConflictError unless event.payload['receipt_id'] == record.id

    check = Chartwebprem::FollowUpEligibility.new(record)
    refused = check.check
    result = refused ? { 'status' => refused } : publish(check, record)
    record.update!(result: record.result.merge(result, 'billing_eligible' => false))
    event.update!(status: result.fetch('status'), attempts: event.attempts + 1)
  end

  def publish(check, record)
    ticket = check.ticket
    inbox = record.account.inboxes.lock.find_by(id: ticket.inbox_id)
    return { 'status' => 'unsupported_channel' } unless inbox&.web_widget? && ticket.can_reply?

    message = ticket.messages.create!(account: record.account, inbox: inbox, content: check.policy.payload.fetch('widget_text'),
                                      message_type: :template, content_type: :text, private: false,
                                      additional_attributes: { resolution_follow_up: record.id })
    { 'message_id' => message.id, 'status' => 'published', 'published_at' => Time.current.utc.iso8601(6) }
  end
end
