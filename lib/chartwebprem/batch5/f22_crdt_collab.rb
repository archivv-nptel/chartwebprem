require 'jwt'

# The collaboration provider owns the shared Y.Doc. Each editor also has
# an encrypted recovery point. Neither presence nor a checkpoint grants send.
class Chartwebprem::Batch5::F22CrdtCollab
  include Chartwebprem::RuntimePrimitives
  FEATURE_ID = 'R21-F22'.freeze
  ENTITY_KEY = 'chartwebprem_collab_crdt_snapshots_f22'.freeze
  EVENT_TYPE = 'com.meridian.r21.r11_crdt_multiplayer_co_editing_presence.v1'.freeze
  CONTRACT = 'contracts.collab.yjs.ws.v1'.freeze
  MAX_BYTES = 131_072

  def initialize(account:, user:, display_id:)
    @account = account
    @user = user
    raise ValidationError unless display_id.to_s.match?(/\A[1-9]\d{0,9}\z/)

    @conversation = account.conversations.find_by(display_id: display_id)
    raise NotFoundError unless @conversation

    @room = "r21-#{account.id}-#{@conversation.id}-public"
  end

  def session
    authorize!
    raise CircuitOpenError if TenantDegradedRegistry.new.degraded?(@account.id)

    url = provider_url
    secret = ENV.fetch('CHARTWEBPREM_R11_TICKET_SECRET')
    raise CircuitOpenError if secret.strip.bytesize < 32

    saved = checkpoint
    { contract: CONTRACT, url: "#{url.to_s.delete_suffix('/')}/#{@room}", ticket: ticket(secret), actor: @user.id,
      version: saved&.version || 0, checkpoint: saved && recover(saved) }
  rescue URI::InvalidURIError, KeyError
    raise CircuitOpenError
  end

  def save(encoded, version)
    raise ValidationError unless version.is_a?(Integer) && version >= 0

    raw = decode(encoded)
    @conversation.with_lock do
      authorize!
      raise CircuitOpenError if TenantDegradedRegistry.new.degraded?(@account.id)

      persist(raw, version)
    end
  end

  private

  def provider_url
    url = URI.parse(ENV.fetch('CHARTWEBPREM_R11_WS_URL'))
    raise CircuitOpenError unless url.scheme == 'wss' && url.host.present? && !url.userinfo && !url.query && !url.fragment

    url
  end

  def authorize!
    membership = @account.account_users.find_by(user_id: @user.id)
    context = { user: @user, account: @account, account_user: membership }
    valid = @account.active? && membership && @conversation.account_id == @account.id && ConversationPolicy.new(context, @conversation).show?
    raise NotFoundError unless valid
  end

  def ticket(secret)
    now = Time.current.to_i
    claims = { iss: 'r21', aud: 'r11', sub: @user.id.to_s, tenant_id: @account.id, room: @room, scope: %w[sync awareness],
               contract: CONTRACT, jti: SecureRandom.uuid, iat: now, exp: now + 60 }
    JWT.encode(claims, secret, 'HS256')
  end

  def identity
    { tenant_id: @account.id, feature_id: "recovery.#{FEATURE_ID}", entity_key: "#{ENTITY_KEY}.#{@conversation.id}.#{@user.id}" }
  end

  def checkpoint
    Chartwebprem::StateRecord.find_by(identity)
  end

  def encryption_key(version)
    Chartwebprem::RuntimePrimitives.hmac_sha256(Chartwebprem::CompositionRoot.signing_secret!, [@room, @user.id, version])
  end

  def decode(encoded)
    raise ValidationError unless encoded.is_a?(String)

    raw = Base64.strict_decode64(encoded)
    raise ValidationError unless raw.bytesize.between?(2, MAX_BYTES)

    raw
  rescue ArgumentError
    raise ValidationError
  end

  def recover(row)
    Base64.strict_encode64(Chartwebprem::RuntimePrimitives.decrypt_aes_gcm(encryption_key(row.version), row.payload))
  rescue ArgumentError, KeyError, OpenSSL::Cipher::CipherError
    raise ConflictError
  end

  def persist(raw, version)
    row = checkpoint
    return { version: row.version, replayed: true } if row && recover(row) == Base64.strict_encode64(raw)

    raise ConflictError unless (row&.version || 0) == version

    row ||= Chartwebprem::StateRecord.new(identity.merge(created_by: @user.id.to_s))
    encrypted = Chartwebprem::RuntimePrimitives.encrypt_aes_gcm(encryption_key(version + 1), raw)
    row.update!(version: version + 1, payload: encrypted)
    { version: row.version, replayed: false }
  end
end
