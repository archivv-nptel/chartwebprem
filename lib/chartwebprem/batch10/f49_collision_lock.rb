# frozen_string_literal: true

# Serialize the first claim on the conversation itself. A lost Redis key must
# not allow a new editor to take over a live lease. Do not store draft bodies.
class Chartwebprem::Batch10::F49CollisionLock
  TTL = 15

  def initialize(conversation, user)
    @conversation = conversation
    @actor = user.id.to_s
    @scope = { tenant_id: conversation.account_id, ticket_id: conversation.id.to_s }
  end

  def claim(draft: nil)
    with_ticket_lock do
      lease = Chartwebprem::CollisionLock.find_or_initialize_by(@scope)
      next false if competing?(lease)
      next false unless yield

      digest = record_revision(lease, draft)
      lease.update!(lock_holder_id: @actor, expires_at_epoch: Time.current.to_i + TTL, draft_sha256: digest)
      true
    end
  end

  def release
    with_ticket_lock do
      lease = Chartwebprem::CollisionLock.find_by(@scope)
      next true unless lease
      next false unless lease.lock_holder_id == @actor && yield

      lease.destroy!
      true
    end
  end

  private

  def with_ticket_lock
    Conversation.transaction do
      Conversation.lock.select(:id).find_by!(account_id: @scope[:tenant_id], id: @conversation.id)
      yield
    end
  end

  def competing?(lease)
    lease.persisted? && lease.lock_holder_id != @actor && lease.expires_at_epoch > Time.current.to_i
  end

  def record_revision(lease, draft)
    return lease.draft_sha256 || Digest::SHA256.hexdigest('') if draft.nil?

    digest = Digest::SHA256.hexdigest(draft)
    if lease.draft_sha256 != digest || lease.lock_holder_id != @actor
      Chartwebprem::DraftRevision.create!(tenant_id: @conversation.account_id, conversation_id: @conversation.id, actor_id: @actor, digest: digest)
    end
    digest
  end
end
