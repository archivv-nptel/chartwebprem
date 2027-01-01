# frozen_string_literal: true

class Chartwebprem::Batch6::F29VoiceTts
  include Chartwebprem::RuntimePrimitives

  FEATURE_ID = 'R21-F29'
  ENTITY = 'chartwebprem_audio_media_sessions_f29'
  EVENT = 'com.meridian.r21.r02_multilingual_tts_r10_voice_command_mode.v1'
  LOCALES = %w[en-US es-ES fr-FR de-DE ja-JP hi-IN].freeze
  CRYPTO = Chartwebprem::RuntimePrimitives

  def initialize(repo:, account:, user:, provider:, secret:)
    @repo = repo
    @account = account
    @actor = user.id
    @provider = provider
    @scope = { tenant_id: account.id, feature_id: FEATURE_ID }
    @secret = CRYPTO.hmac_sha256(secret, [FEATURE_ID, account.id, @actor])
  end

  def list
    @repo.list_states(**@scope, limit: 25, filter: { owner: @actor.to_s }).map { |row| present(row) }
  end

  def create(text, locale, key)
    validate_input(text, locale)
    digest = CRYPTO.hmac_sha256(@secret, [locale, text, key])
    row = @account.with_lock do
      @repo.replay_for(key, digest) || persist(text, locale, key, digest)
    end
    present(row).merge(replayed: row[:replayed])
  end

  def remove(id, version)
    owned(id, version)
    @repo.delete_state(**@scope, id: id, expected_version: version)
  end

  def stream(id)
    session = present(owned(id))
    delivery = CRYPTO.hmac_sha256(@secret, ['synthesize', id, session[:version]])
    Enumerator.new do |out|
      @provider.stream(session, delivery) do |chunk|
        out << "#{JSON.generate(pcm: Base64.strict_encode64(chunk))}\n"
      end
      out << "#{JSON.generate(done: true)}\n"
    rescue CircuitOpenError
      out << "#{JSON.generate(error: 'audio_unavailable')}\n"
    end
  end

  def preview(id, version, data, key)
    session = present(owned(id, version))
    request_id = CRYPTO.hmac_sha256(@secret, [id, version, key, data['mime'], data['audio']])
    intent = @provider.recognize(session, data['audio'], data['mime'], request_id)
    proof = verifier.generate([intent, request_id], purpose: purpose(id, version), expires_in: 45.seconds)
    { intent: intent, proof: proof, version: version }
  end

  def confirm(id, version, proof)
    row = owned(id, version)
    intent, request_id = verifier.verified(proof, purpose: purpose(id, version))
    raise ValidationError unless Chartwebprem::VoiceProvider::INTENTS.include?(intent)

    if intent == 'delete'
      remove(id, version)
      return { action: intent }
    end

    payload = row[:payload].merge('last_command' => request_id, 'intent' => intent)
    updated = @repo.update_state(**@scope, id: id, expected_version: version, payload: payload)
    { action: intent, item: present(updated) }
  end

  private

  def validate_input(text, locale)
    raise ValidationError unless LOCALES.include?(locale) && text.is_a?(String) && text.present? && text.bytesize <= 1500
    raise ValidationError if text.match?(/[\x00-\x08\x0b\x0c\x0e-\x1f]/)
  end

  def persist(text, locale, key, digest)
    envelope = CRYPTO.encrypt_aes_gcm(CRYPTO.hmac_sha256(@secret, digest), text)
    payload = { owner: @actor.to_s, request_digest: digest, locale: locale, utterance: envelope }
    @repo.create_state(**@scope, actor_id: @actor, entity_key: ENTITY, payload: payload, idempotency_key: key)
  end

  def owned(id, version = nil)
    row = @repo.find_state(**@scope, id: id)
    raise NotFoundError unless row[:created_by] == @actor.to_s && row[:payload]['owner'] == @actor.to_s
    raise ConflictError if version && row[:version] != version

    row
  end

  def present(row)
    payload = row[:payload]
    key = CRYPTO.hmac_sha256(@secret, payload.fetch('request_digest'))
    text = CRYPTO.decrypt_aes_gcm(key, payload.fetch('utterance')).force_encoding(Encoding::UTF_8)
    raise CircuitOpenError unless text.valid_encoding?

    row.slice(:id, :version, :created_at).merge(locale: payload.fetch('locale'), text: text, event: event(row))
  rescue KeyError, ArgumentError, OpenSSL::Cipher::CipherError
    raise CircuitOpenError
  end

  def event(row)
    { specversion: '1.0', type: EVENT, source: "/accounts/#{@account.id}/voice", id: "#{row[:id]}:#{row[:version]}" }
  end

  def verifier
    ActiveSupport::MessageVerifier.new(@secret, digest: 'SHA256', serializer: JSON)
  end

  def purpose(id, version)
    "voice-confirm:#{id}:#{version}"
  end
end
