class Conversations::ReplySend
  class Conflict < StandardError; end
  class InvalidKey < StandardError; end

  def initialize(conversation, user, key, body)
    raise InvalidKey unless key.is_a?(String) && key.match?(/\A[!-~]{1,128}\z/)

    @conversation = conversation
    @user = user
    @key = key
    @digest = Digest::SHA256.hexdigest(JSON.generate(canonical(body)))
  end

  # The public reply and its durable receipt must commit before delivery.
  # A retry reads the original message, even if another editor now has the lease.
  def perform
    @conversation.with_lock do
      row = receipts.find_by(request_key: @key)
      next replay(row) if row

      message = yield
      next unless message

      receipts.create!(request_key: @key, payload_sha256: @digest, message: message)
      message
    end
  end

  private

  def receipts
    Chartwebprem::ReplySendReceipt.where(account_id: @conversation.account_id, conversation_id: @conversation.id, user_id: @user.id)
  end

  def replay(row)
    raise Conflict unless row.payload_sha256 == @digest

    @conversation.messages.find(row.message_id)
  end

  def canonical(value)
    case value
    when Hash then value.sort.to_h.transform_values { |item| canonical(item) }
    when Array then value.map { |item| canonical(item) }
    when ActionDispatch::Http::UploadedFile
      [value.original_filename, value.content_type, Digest::SHA256.file(value.tempfile.path).hexdigest]
    else value
    end
  end
end
