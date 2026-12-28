# A read-through view of Chatwoot. Never duplicate the contents of an inbound
# message in a second system or convert a private handoff to a public send.
class Chartwebprem::InboxMessages
  CHANNELS = { 'Channel::WebWidget' => 'web', 'Channel::Email' => 'email', 'Channel::Whatsapp' => 'whatsapp' }.freeze

  def initialize(account, actor, repository)
    @account = account
    @actor = actor
    @repository = repository
  end

  def recent
    messages.preload(:conversation, :inbox).order(created_at: :desc, id: :desc).limit(50).map do |message|
      { id: message.id, conversation_id: message.conversation.display_id, channel: CHANNELS.fetch(message.inbox.channel_type),
        excerpt: message.content.first(200), checksum: checksum(message) }
    end
  end

  def handoff(id, digest, key)
    @account.with_lock do
      message = messages.lock('FOR UPDATE OF messages').find(id)
      raise Chartwebprem::RuntimePrimitives::ConflictError unless checksum(message) == digest

      yield message.conversation
      receipt = @repository.create_state(tenant_id: @account.id, actor_id: @actor.id, feature_id: 'R21-F02',
                                         entity_key: "handoff-#{message.id}", idempotency_key: key,
                                         payload: { record_type: 'handoff', message_id: id, checksum: digest })
      create_note(message) unless receipt[:replayed]
      receipt
    end
  end

  private

  def messages
    @account.messages.incoming.joins(:conversation, :inbox).where(private: false, content_type: :text)
            .where(conversations: { account_id: @account.id }, inboxes: { account_id: @account.id, channel_type: CHANNELS.keys })
            .where('messages.inbox_id = conversations.inbox_id').where.not(content: [nil, ''])
  end

  def checksum(message)
    Digest::SHA256.hexdigest(message.content)
  end

  def create_note(message)
    channel = CHANNELS.fetch(message.inbox.channel_type)
    attrs = { content: "Review requested for #{channel} message ##{message.id}.", private: true, content_type: 'text' }
    Messages::MessageBuilder.new(@actor, message.conversation, attrs).perform
  end
end
