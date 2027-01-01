# frozen_string_literal: true

class Chartwebprem::Batch6::F26EmailEdge
  include Chartwebprem::RuntimePrimitives

  FEATURE_ID = 'R21-F26'
  ENTITY = 'chartwebprem_comms_delivery_log_f26'
  CRYPTO = Chartwebprem::RuntimePrimitives
  attr_reader :account, :user, :relay

  def initialize(repo:, account:, user:, relay:)
    @repo = repo
    @account = account
    @user = user
    @relay = relay
    @scope = { tenant_id: account.id, feature_id: FEATURE_ID }
  end

  def list
    @repo.list_states(**@scope, limit: 50).map { |row| present(row) }
  end

  def show(id)
    present(find(id))
  end

  def enqueue(number, text, key)
    raise ValidationError unless number.is_a?(Integer) && number.between?(1, 2_147_483_647)

    row = account.with_lock do
      thread = conversation(number)
      digest = CRYPTO.sha256_hex([thread.id, thread.contact_id, address(thread), relay.domain, text])
      @repo.replay_for(key, digest) || persist(thread, digest, text, key)
    end
    schedule(row)
  end

  def retry_delivery(id, expected)
    row = find(id)
    raise ConflictError unless row[:version] == expected && %w[queued deferred].include?(row[:payload]['status'])
    raise Pundit::NotAuthorizedError unless row[:created_by] == user.id.to_s

    destination(row)
    schedule(row)
  end

  # No SQL lock is held across the network. R25 must honor this stable delivery
  # ID even if the process dies between provider acceptance and local commit.
  def dispatch(id)
    row = find(id)
    return if row[:payload]['status'] == 'delivered'

    thread = destination(row)
    receipt = relay.deliver(id, address(thread), decrypt(row))
    finish(row, 'delivered', receipt)
  rescue Chartwebprem::R25Relay::Rejected
    finish(row, 'deferred', nil)
  rescue CircuitOpenError
    finish(row, 'deferred', nil)
    raise
  end

  def record_reply(row)
    data = row[:payload]
    next_state = data.merge('reply_count' => data.fetch('reply_count', 0) + 1)
    @repo.update_state(**@scope, id: row[:id], expected_version: row[:version], payload: next_state)
  end

  def find(id)
    @repo.find_state(**@scope, id: id)
  end

  def destination(row)
    data = row[:payload]
    thread = conversation(data.fetch('conversation_id'))
    raise NotFoundError unless data['thread_id'] == thread.id && data['sender_domain'] == relay.domain
    raise NotFoundError unless data['contact_id'] == thread.contact_id && data['recipient_hash'] == CRYPTO.sha256_hex(address(thread))
    raise NotFoundError unless row[:created_by] == user.id.to_s

    thread
  end

  def address(thread)
    thread.contact.email.to_s.strip.downcase
  end

  private

  def conversation(number)
    member = account.account_users.administrator.find_by!(user_id: user.id)
    thread = account.conversations.eager_load(:contact, :inbox).find_by!(display_id: number)
    context = { user: user, account: account, account_user: member }
    raise Pundit::NotAuthorizedError unless ConversationPolicy.new(context, thread).show?

    validate_contact!(thread)

    thread
  rescue ActiveRecord::RecordNotFound
    raise NotFoundError
  end

  def validate_contact!(thread)
    raise NotFoundError unless account.active? && thread.contact&.account_id == account.id && thread.inbox&.account_id == account.id
    raise ValidationError unless address(thread).match?(URI::MailTo::EMAIL_REGEXP)
  end

  def encryption_key(digest)
    CRYPTO.hmac_sha256(Chartwebprem::CompositionRoot.signing_secret!, [FEATURE_ID, account.id, digest])
  end

  def decrypt(row)
    data = row[:payload]
    CRYPTO.decrypt_aes_gcm(encryption_key(data.fetch('request_digest')), data.fetch('envelope')).force_encoding('UTF-8')
  end

  def persist(thread, digest, text, key)
    data = { 'conversation_id' => thread.display_id, 'thread_id' => thread.id, 'sender_domain' => relay.domain,
             'contact_id' => thread.contact_id, 'recipient_hash' => CRYPTO.sha256_hex(address(thread)), 'status' => 'queued',
             'request_digest' => digest, 'envelope' => CRYPTO.encrypt_aes_gcm(encryption_key(digest), text) }
    @repo.create_state(**@scope, actor_id: user.id, entity_key: "#{ENTITY}:#{thread.id}", payload: data, idempotency_key: key)
  end

  def schedule(row)
    result = present(row)
    return result if row[:payload]['status'] == 'delivered'

    job = Chartwebprem::EmailDeliveryJob.perform_later(account.id, row[:id])
    job ? result : result.merge(recovery_required: true)
  rescue Redis::BaseError, RedisClient::Error, ConnectionPool::TimeoutError, ActiveJob::EnqueueError
    result.merge(recovery_required: true)
  end

  def finish(row, status, receipt)
    account.with_lock do
      current = find(row[:id])
      next if current[:payload]['status'] == 'delivered'

      data = current[:payload].merge('status' => status, 'receipt_id' => receipt)
      data.delete('envelope') if receipt
      @repo.update_state(**@scope, id: current[:id], expected_version: current[:version], payload: data)
    end
  end

  def present(row)
    row.slice(:id, :version, :created_at, :replayed).merge(row[:payload].slice('conversation_id', 'status', 'sender_domain', 'reply_count'))
  end
end
