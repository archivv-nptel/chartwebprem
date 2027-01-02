class Chartwebprem::FollowUpCheckJob < ApplicationJob
  self.enqueue_after_transaction_commit = true
  queue_as :default

  def perform(account_id, receipt_id)
    record = Chartwebprem::OperationReceipt.find_by(account_id: account_id, feature_id: 'R21-F46', id: receipt_id)
    return unless record

    record.account.with_lock do
      record.lock!
      next unless record.result['status'] == 'scheduled'
      next if Time.current < Time.iso8601(record.result.fetch('due_at'))

      outcome = Chartwebprem::FollowUpEligibility.new(record).check
      result = outcome ? { status: outcome } : enqueue_follow_up(record)
      record.update!(result: record.result.merge(result.stringify_keys))
    end
  end

  private

  def enqueue_follow_up(record)
    payload = { receipt_id: record.id, conversation_id: record.conversation_id, resolution_id: record.result['resolution_id'] }
    event = Chartwebprem::OutboxEvent.create!(tenant_id: record.account_id, feature_id: record.feature_id, payload: payload,
                                              payload_sha256: Digest::SHA256.hexdigest(payload.to_json),
                                              event_type: 'com.meridian.r21.follow_up.requested.v1')
    Chartwebprem::DeliverFollowUpJob.perform_later(record.account_id, record.id) if record.result['delivery'] == 'widget'
    { status: 'awaiting_delivery', event_id: event.id }
  end
end
