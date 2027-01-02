# frozen_string_literal: true

class Chartwebprem::Batch7::F34OfflinePwa
  include Chartwebprem::RuntimePrimitives

  FEATURE_ID = 'R21-F34'
  EVENT = 'com.meridian.r21.offline_first_responsive_pwa_push_alerts.v1'
  ENTITY = 'chartwebprem_mobile_sync_cursors_f34'

  def initialize(repo:, account:, user:)
    @repo = repo
    @account = account
    @user = user
    @scope = { tenant_id: account.id, feature_id: FEATURE_ID }
  end

  def index
    rows = @repo.list_states(**@scope, limit: 50, filter: { owner: @user.id.to_s })
    { items: rows.map { |row| present(row) }, actor_id: @user.id }
  end

  def create(input, key)
    payload = normalize(input).merge('owner' => @user.id.to_s)
    digest = Digest::SHA256.hexdigest(JSON.generate(payload.sort))
    @account.with_lock do
      prior = @repo.replay_for(key, digest)
      next present(prior).merge(replayed: true) if prior

      ensure_unique!(payload)
      payload['request_digest'] = digest
      row = @repo.create_state(**@scope, actor_id: @user.id, entity_key: ENTITY, payload: payload, idempotency_key: key)
      present(row).merge(replayed: false)
    end
  end

  def update(id, version, input)
    raise ValidationError unless [true, false].include?(input.fetch('push_enabled'))

    @account.with_lock do
      row = owned(id, version)
      present(@repo.update_state(**@scope, id: id, expected_version: version, payload: row[:payload].merge(input)))
    end
  end

  def remove(id, version)
    @account.with_lock do
      owned(id, version)
      @repo.delete_state(**@scope, id: id, expected_version: version)
    end
  end

  def deliver(id, version, data, key)
    @account.with_lock do
      row = @repo.find_state(**@scope, id: id)
      raise NotFoundError unless row[:created_by] == @user.id.to_s

      ticket = conversation(data['conversation_id'])
      digest = Chartwebprem::RuntimePrimitives.hmac_sha256(queue_key(row), data.values_at('conversation_id', 'text', 'last_message_id'))
      prior = row[:payload]['receipts'][key]
      return replay(prior, digest, row) if prior

      raise ConflictError unless row[:version] == version

      ticket.with_lock { send_reply(row, ticket, data, key, digest) }
    end
  end

  private

  def ensure_unique!(data)
    filter = data.slice('owner', 'device_id')
    raise ConflictError if @repo.list_states(**@scope, limit: 1, filter: filter).any?
  end

  def owned(id, version)
    row = @repo.find_state(**@scope, id: id)
    raise NotFoundError unless row[:created_by] == @user.id.to_s
    raise ConflictError unless row[:version] == version

    row
  end

  def conversation(number)
    raise ValidationError unless number.is_a?(Integer) && number.positive?

    @repo.check_actor!(@account.id, @user.id)
    ticket = @account.conversations.find_by(display_id: number)
    context = { account: @account, user: @user, account_user: @account.account_users.find_by(user_id: @user.id) }
    raise NotFoundError unless ticket && ConversationPolicy.new(context, ticket).show?

    ticket
  end

  def queue_key(row)
    secret = Chartwebprem::CompositionRoot.signing_secret!
    Chartwebprem::RuntimePrimitives.hmac_sha256(secret, [FEATURE_ID, 'offline-v1', @account.id, @user.id, row[:id]])
  end

  def present(row)
    event = { specversion: '1.0', type: EVENT, source: "/accounts/#{@account.id}/devices", id: "#{row[:id]}:#{row[:version]}" }
    row.slice(:id, :version).merge(row[:payload].except('owner', 'request_digest', 'receipts')).merge(event: event, queue_key: queue_key(row))
  end

  def normalize(input)
    device = input['device_id']
    raise ValidationError unless device.is_a?(String) && device.match?(/\A[a-zA-Z0-9_-]{16,64}\z/)

    input.merge('push_enabled' => false, 'receipts' => {})
  end

  def replay(receipt, digest, row)
    raise ConflictError unless receipt['digest'] == digest

    present(row).merge(message_id: receipt['id'], replayed: true)
  end

  def valid_text?(text)
    text.is_a?(String) && text.present? && text.bytesize <= 4096
  end

  def send_reply(row, ticket, data, key, digest)
    text = data['text']
    raise ValidationError unless valid_text?(text)
    raise ConflictError unless data['last_message_id'] == (ticket.messages.maximum(:id) || 0)
    raise ConflictError if ticket.resolved? || row[:payload]['receipts'].size >= 500

    input = ActionController::Parameters.new(content: text, message_type: 'outgoing', private: false)
    message = Messages::MessageBuilder.new(@user, ticket, input).perform
    save_receipt(row, key, digest, message.id)
  end

  def save_receipt(row, key, digest, message_id)
    payload = row[:payload].deep_dup
    payload['receipts'][key] = { 'digest' => digest, 'id' => message_id }
    updated = @repo.update_state(**@scope, id: row[:id], expected_version: row[:version], payload: payload)
    present(updated).merge(message_id: message_id, replayed: false)
  end
end
