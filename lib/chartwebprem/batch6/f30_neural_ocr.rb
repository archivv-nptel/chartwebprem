# frozen_string_literal: true

class Chartwebprem::Batch6::F30NeuralOcr
  include Chartwebprem::RuntimePrimitives

  FEATURE_ID = 'R21-F30'
  ENTITY = 'chartwebprem_ocr_extraction_jobs_f30'
  EVENT = 'com.meridian.r21.r34_neural_ocr_r43_attachment_ingestion.v1'
  CRYPTO = Chartwebprem::RuntimePrimitives

  def initialize(repo:, account:, user:, pipeline:, secret:)
    @repo = repo
    @account = account
    @user = user
    @pipeline = pipeline
    @scope = { tenant_id: account.id, feature_id: FEATURE_ID }
    @secret = CRYPTO.hmac_sha256(secret, [FEATURE_ID, account.id, user.id])
  end

  def list
    rows = @repo.list_states(**@scope, limit: 25, filter: { owner: @user.id.to_s })
    rows.filter_map do |row|
      verify_source(row[:payload])
      summary(row)
    rescue NotFoundError
      nil
    end
  end

  def create(id, key)
    raise ValidationError unless id.is_a?(Integer) && id.between?(1, 2_147_483_647)

    file = source(id)
    info = { 'owner' => @user.id.to_s, 'attachment' => id, 'blob' => file.id }
    digest = CRYPTO.hmac_sha256(@secret, info)
    prior = existing(key, digest, info)
    return prior if prior

    result = @pipeline.extract(file, digest) { verify_source(info) }
    @account.with_lock do
      verify_source(info)
      existing(key, digest, info) || persist(info, digest, key, result)
    end
  end

  def show(id)
    row = owned(id)
    data = row[:payload]
    verify_source(data)
    result = CRYPTO.decrypt_aes_gcm(@secret, data.fetch('encrypted'))
    summary(row).merge(result: JSON.parse(result))
  rescue JSON::ParserError, OpenSSL::Cipher::CipherError, KeyError, ArgumentError
    raise CircuitOpenError
  end

  def remove(id, expected)
    owned(id)
    @repo.delete_state(**@scope, id: id, expected_version: expected)
  end

  private

  def owned(id)
    row = @repo.find_state(**@scope, id: id)
    raise NotFoundError unless row[:created_by] == @user.id.to_s

    row
  end

  def existing(key, digest, info)
    row = @repo.replay_for(key, digest) || @repo.list_states(**@scope, limit: 1, filter: info).first
    summary(row).merge(replayed: true) if row
  end

  def persist(info, digest, key, result)
    encrypted = CRYPTO.encrypt_aes_gcm(@secret, JSON.generate(result))
    payload = info.merge('request_digest' => digest, 'encrypted' => encrypted, 'engine' => result[:engine])
    row = @repo.create_state(**@scope, actor_id: @user.id, entity_key: "#{ENTITY}:#{info['attachment']}",
                                       payload: payload, idempotency_key: key)
    summary(row).merge(replayed: false)
  end

  def verify_source(data)
    raise NotFoundError unless source(data['attachment']).id == data['blob']
  end

  def source(id)
    @repo.check_actor!(@account.id, @user.id)
    file = Attachment.find_by(account: @account, id: id)
    raise NotFoundError unless file&.file&.attached? && file.message.account_id == @account.id

    ticket = file.message.conversation
    context = { account: @account, user: @user, account_user: @account.account_users.find_by(user_id: @user.id) }
    raise NotFoundError unless ticket.account_id == @account.id && ConversationPolicy.new(context, ticket).show?

    file.file.blob
  end

  def summary(row)
    event = { specversion: '1.0', source: "/accounts/#{@account.id}/ocr", id: row[:id], type: EVENT }
    row.slice(:id, :version, :created_at).merge(attachment_id: row[:payload]['attachment'], engine: row[:payload]['engine'], event: event)
  end
end
