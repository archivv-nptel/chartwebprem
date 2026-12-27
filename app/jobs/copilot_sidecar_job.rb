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
    result = current_adapter.perform(task)
    save_result(task, result)
  rescue Pundit::NotAuthorizedError
    @run.stop!('R21_ACCESS_REVOKED')
  rescue *Core::Ts::CopilotSidecarService::POOL_ERRORS, Timeout::Error
    unavailable
  end

  def current_adapter
    account = Account.find(@run.tenant_id)
    membership = account.account_users.find(@run.account_user_id)
    conversation = account.conversations.find(@run.conversation_id)
    Core::Ts::CopilotSidecarAdapter.new(membership, conversation)
  end

  def save_result(task, result)
    # A slow provider call can outlive the operator's permission. Re-read
    # membership and conversation visibility before persisting any output.
    current_adapter.authorize!(task)
    return unavailable unless result.is_a?(Hash)
    return @run.stop!('R21_QUOTA_EXCEEDED') if result[:error_code] == 429

    message = result[:message]
    return unavailable if result[:error] || result[:error_code] || !valid_message?(message)

    @run.record_result!(task, message.truncate(ApplicationRecord::MAX_TEXT_COLUMN_LENGTH))
  end

  def valid_message?(text)
    text.is_a?(String) && text.valid_encoding? && text.present? && text.exclude?("\0")
  end

  def unavailable
    @run.stop!('OWN04_PROVIDER_UNAVAILABLE', fallback: true)
  end
end
