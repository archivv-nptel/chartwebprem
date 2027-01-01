# frozen_string_literal: true

class Chartwebprem::R25Inbox
  include Chartwebprem::RuntimePrimitives

  FEATURE = 'R21-F26.inbound'
  FIELDS = %w[contract schema_version tenant_id delivery_id receipt_id reply_token sender_email message_id message_text auto_submitted].freeze
  UUID = /\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/

  def initialize(data)
    @data = data
    validate!
    @tenant = data['tenant_id']
    @id = data['delivery_id']
    @relay = Chartwebprem::R25Relay.new(@tenant)
  end

  def receive(channel, stamp, signature, raw)
    @relay.authenticate!(channel, stamp, signature, raw)
    raise RateLimitError unless TenantRateLimiter.new.allow?(@tenant)

    @edge = Chartwebprem::CompositionRoot.delivery_owner(@tenant, @id, @relay)
    @edge.account.with_lock do
      row = @edge.find(@id)
      thread = @edge.destination(row)
      verify_sender!(row, thread)
      next { suppressed: true } unless @data['auto_submitted'] == 'no'

      append_once(row, thread)
    end
  end

  private

  def validate!
    raise ValidationError unless @data.is_a?(Hash) && @data.keys.sort == FIELDS.sort
    raise ValidationError unless @data['contract'] == Chartwebprem::R25Relay::CONTRACT && @data['schema_version'].eql?(1)

    validate_tenant!
    raise ValidationError unless (FIELDS - %w[schema_version tenant_id]).all? { |field| text?(@data[field]) }

    validate_identifiers!
  end

  def validate_tenant!
    tenant = @data['tenant_id']
    raise ValidationError unless tenant.is_a?(Integer) && tenant.between?(1, 2_147_483_647)
  end

  def text?(value)
    value.is_a?(String) && value.present? && value.bytesize <= 32_768 && value.exclude?("\0")
  end

  def validate_identifiers!
    raise ValidationError unless @data['delivery_id'].match?(UUID) && @data['reply_token'].match?(/\A[0-9a-f]{64}\z/)
    raise ValidationError unless @data['sender_email'].bytesize <= 254 && @data['sender_email'].match?(URI::MailTo::EMAIL_REGEXP)
    raise ValidationError unless @data['receipt_id'].match?(Chartwebprem::R25Relay::ID)

    @mid = @data['message_id'].sub(/\A<([^<>]+)>\z/, '\1')
    raise ValidationError unless @mid.match?(Chartwebprem::R25Relay::ID)
  end

  def verify_sender!(row, thread)
    payload = row[:payload]
    raise ConflictError unless payload['status'] == 'delivered'
    raise NotFoundError unless Chartwebprem::AuthGuard.secure_compare(payload['receipt_id'], @data['receipt_id'])
    raise NotFoundError unless Chartwebprem::AuthGuard.secure_compare(@relay.token(@id), @data['reply_token'])
    raise NotFoundError unless @edge.address(thread) == @data['sender_email'].downcase
  end

  def receipts
    @receipts ||= Chartwebprem::Persistence::DomainRepository.new(account: @edge.account, user: @edge.user, feature: FEATURE,
                                                                  signing_secret: Chartwebprem::CompositionRoot.signing_secret!)
  end

  def append_once(row, thread)
    key = "r25:#{Digest::SHA256.hexdigest(@mid)}"
    digest = Chartwebprem::RuntimePrimitives.sha256_hex([@tenant, @id, @data['receipt_id'], @data['message_text']])
    prior = receipts.replay_for(key, digest)
    return { message_id: prior[:payload]['message_id'], replayed: true } if prior

    message = append_message(thread, key)
    receipts.create_state(tenant_id: @tenant, feature_id: FEATURE, actor_id: @edge.user.id, entity_key: "reply:#{thread.id}",
                          idempotency_key: key, payload: { 'delivery_id' => @id, 'message_id' => message.id, 'request_digest' => digest })
    @edge.record_reply(row)
    { message_id: message.id, replayed: false }
  end

  def append_message(thread, key)
    thread.messages.create!(account: @edge.account, inbox: thread.inbox, sender: thread.contact, message_type: :incoming,
                            content_type: :text, source_id: key, content: @data['message_text'])
  end
end
