class Core::Ts::CopilotSidecarService
  class KeyConflict < StandardError; end

  POOL_ERRORS = [Redis::BaseError, RedisClient::Error, ConnectionPool::TimeoutError, ActiveRecord::ConnectionTimeoutError].freeze

  def initialize(account_user:, conversation:)
    @account_user = account_user
    @conversation = conversation
  end

  def submit(key:, payload:)
    run = CopilotSidecarRun.find_or_create_by!(tenant_id: @account_user.account_id, idempotency_key: key) do |record|
      record.account_user = @account_user
      record.conversation = @conversation
      record.payload_json = payload
    end

    raise KeyConflict unless run.account_user_id == @account_user.id && run.conversation_id == @conversation.id && run.payload_json == payload

    run.verify!
    enqueue(run) if run.previously_new_record?
    run
  end

  private

  def enqueue(run)
    return if CopilotSidecarJob.perform_later(run.tenant_id, run.id)

    run.stop!('R21_QUEUE_UNAVAILABLE', fallback: true)
  rescue ActiveJob::EnqueueError, *POOL_ERRORS
    run.stop!('R21_QUEUE_UNAVAILABLE', fallback: true)
  end
end
