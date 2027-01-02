class Conversations::ReplyLock
  TTL = Chartwebprem::Batch10::F49CollisionLock::TTL

  def initialize(conversation, user)
    @key = format(Redis::RedisKeys::CONVERSATION_REPLY_LOCK, account_id: conversation.account_id, conversation_id: conversation.id)
    @owner = user.id.to_s
    @lease = Chartwebprem::Batch10::F49CollisionLock.new(conversation, user)
  end

  def claim(draft: nil)
    @lease.claim(draft: draft) { change_owner { |transaction| transaction.set(@key, @owner, ex: TTL) } }
  end

  def release
    @lease.release { change_owner { |transaction| transaction.del(@key) } }
  end

  private

  def change_owner(&)
    Redis::Alfred.with do |redis|
      redis.watch(@key) do
        owner = redis.get(@key)
        if owner && owner != @owner
          redis.unwatch
          next false
        end

        redis.multi(&).present?
      end
    end
  end
end
