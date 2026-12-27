class CopilotSidecarJob < ApplicationJob
  queue_as :default

  # Conversation and membership deletion remove the run, including during a provider call.
  discard_on ActiveRecord::RecordNotFound

  def perform(tenant_id, run_id)
    @run = CopilotSidecarRun.find_by(tenant_id: tenant_id, id: run_id)
    return unless @run&.claim!

    @run.payload_json.fetch('steps').each do |step|
      execute(step.first)
      break if @run.terminal?
    end
  end

  private

  def execute(task)
    # Recheck membership and conversation access for each billable task.
    account = Account.find(@run.tenant_id)
    membership = account.account_users.find(@run.account_user_id)
    conversation = account.conversations.find(@run.conversation_id)
    result = Core::Ts::CopilotSidecarAdapter.new(membership, conversation).perform(task)

    return @run.stop!('R21_QUOTA_EXCEEDED') if result&.dig(:error_code) == 429

    message = result&.dig(:message)
    return @run.stop!('OWN04_PROVIDER_UNAVAILABLE', fallback: true) unless message.is_a?(String) && message.present? && !result[:error]

    @run.record_result!(task, message.truncate(ApplicationRecord::MAX_TEXT_COLUMN_LENGTH))
  rescue Pundit::NotAuthorizedError
    @run.stop!('R21_ACCESS_REVOKED')
  rescue *Core::Ts::CopilotSidecarService::POOL_ERRORS, Timeout::Error
    @run.stop!('OWN04_PROVIDER_UNAVAILABLE', fallback: true)
  end
end
