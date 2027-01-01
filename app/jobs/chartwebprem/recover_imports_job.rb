# A running checkpoint is a durable request for a specific chunk. Re-enqueue
# it after a crash between committing the checkpoint and pushing to Redis.
class Chartwebprem::RecoverImportsJob < ApplicationJob
  queue_as :scheduled_jobs

  def perform
    pending = Chartwebprem::StateRecord.where(feature_id: 'operations.R21-F19', status: 'active')
                                       .where("payload->>'stage' = 'running'").where(updated_at: ...2.minutes.ago)
    pending.select(:tenant_id, :id, :version, "payload->>'operator' AS operator_id").find_each(batch_size: 100) do |row|
      next unless row.operator_id.to_s.match?(/\A[1-9]\d*\z/)
      next unless AccountUser.administrator.exists?(account_id: row.tenant_id, user_id: row.operator_id)

      Chartwebprem::ImportContactsJob.perform_later(row.tenant_id, row.operator_id.to_i, row.id, row.version)
    end
  end
end
