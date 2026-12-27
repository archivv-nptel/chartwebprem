class Internal::ExpireCopilotSidecarRunsJob < ApplicationJob
  queue_as :scheduled_jobs

  STALLED_AFTER = 15.minutes
  RETENTION = 1.day
  BATCH_SIZE = 1000

  def perform
    CopilotSidecarRun.where(created_at: ..RETENTION.ago).in_batches(of: BATCH_SIZE).delete_all

    # A worker that died during a provider call may already have incurred a charge.
    # Send the agent back to the conversation instead of repeating that call.
    cutoff = STALLED_AFTER.ago
    CopilotSidecarRun.where(status: %w[queued running], updated_at: ..cutoff).limit(BATCH_SIZE).find_each do |run|
      run.stop!('R21_WORKER_UNAVAILABLE', fallback: true, before: cutoff)
    rescue ActiveRecord::RecordNotFound
      next
    rescue CopilotSidecarRun::InvalidChecksum
      Rails.logger.error("Skipping corrupt copilot run #{run.id} during recovery")
    end
  end
end
