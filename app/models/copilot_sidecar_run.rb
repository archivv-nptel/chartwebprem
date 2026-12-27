class CopilotSidecarRun < ApplicationRecord
  self.table_name = 'chartwebprem_core_f01_state_f01'

  class InvalidChecksum < StandardError; end

  belongs_to :account, foreign_key: :tenant_id, inverse_of: false
  belongs_to :account_user
  belongs_to :conversation

  attr_readonly :tenant_id, :account_user_id, :conversation_id, :idempotency_key, :payload_json
  enum :status, { queued: 'queued', running: 'running', completed: 'completed', degraded: 'degraded', failed: 'failed' }, validate: true

  validates :idempotency_key, format: { with: Core::Ts::CopilotSidecarSchema::KEY_FORMAT }
  validates :payload_json, presence: true
  validate :same_account, on: :create
  before_validation :initial_checkpoint, on: :create

  def terminal?
    completed? || degraded? || failed?
  end

  def claim!
    with_lock do
      next false unless queued?

      transition!('running')
    end
  end

  def record_result!(task, message)
    with_lock do
      next false unless running?

      steps = payload_json.fetch('steps')
      index = checkpoints.count { |event| event.key?('task') }
      next false unless steps.dig(index, 0) == task

      next_status = index + 1 == steps.size ? 'completed' : 'running'
      transition!(next_status, 'task' => task, 'message' => message)
    end
  end

  def stop!(code, fallback: false, before: nil)
    with_lock do
      next if terminal? || (before && updated_at > before)

      details = { 'code' => code, 'correlation_id' => "r21-f01-#{id}", 'retryable' => fallback, 'degraded_fallback_used' => fallback }
      details['action'] = 'review_conversation' if fallback
      transition!(fallback ? 'degraded' : 'failed', details)
    end
  end

  def verify!
    previous = nil
    checkpoints.each do |checkpoint|
      previous = checksum(previous, checkpoint)
      raise InvalidChecksum unless previous == checkpoint['audit_checksum']
    end
    raise InvalidChecksum unless previous == audit_checksum && checkpoints.last&.fetch('status') == status

    self
  end

  private

  def same_account
    errors.add(:account_user, :invalid) unless account_user&.account_id == tenant_id
    return if conversation && conversation.account_id == tenant_id && conversation.display_id == payload_json&.dig('conversation_id')

    errors.add(:conversation, :invalid)
  end

  def initial_checkpoint
    return if payload_json.blank?

    self.checkpoints = []
    self.audit_checksum = nil
    append_checkpoint('queued', {})
  end

  def transition!(next_status, details = {})
    verify!
    append_checkpoint(next_status, details)
    save!
  end

  def append_checkpoint(next_status, details)
    self.status = next_status
    event = details.merge('id' => checkpoints.size + 1, 'status' => status)
    self.audit_checksum = checksum(audit_checksum, event)
    checkpoints << event.merge('audit_checksum' => audit_checksum)
  end

  # JSONB may reorder object keys. The compiled steps and their dependencies are ordered arrays.
  def checksum(previous, event)
    identity = [tenant_id, account_user_id, conversation_id, idempotency_key]
    Digest::SHA256.hexdigest([identity, payload_json.sort, previous, event.except('audit_checksum').sort].to_json)
  end
end
