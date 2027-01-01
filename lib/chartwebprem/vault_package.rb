require 'base64'
require 'jwt'

# R08 clients seal and open MLS application messages. This server only accepts
# a short-lived, signed statement binding the exact bytes to a tenant and epoch.
class Chartwebprem::VaultPackage
  include Chartwebprem::RuntimePrimitives

  PACKAGE_KEYS = %w[attestation ciphertext].freeze
  FIELDS = %w[iss aud sub tenant_id purpose vault_id epoch version sha256 iat exp].freeze
  PURPOSE = 'r08.openmls.application.v1'.freeze
  UUID = /\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/

  def initialize(account_id, actor_id)
    @tenant = account_id.to_s
    @actor = actor_id.to_s
  end

  def verify(package)
    raise ValidationError unless package.is_a?(Hash) && package.keys.sort == PACKAGE_KEYS
    raise ValidationError unless bounded?(package['attestation'], 8192)

    claims = JWT.decode(package['attestation'], public_key, true, algorithm: 'RS256').first
    validate!(claims)
    digest = checksum(package['ciphertext'])
    raise ForbiddenError unless ActiveSupport::SecurityUtils.secure_compare(digest, claims['sha256'].to_s)

    package.merge(claims.slice('vault_id', 'epoch', 'version', 'sha256'))
  rescue JWT::DecodeError, ArgumentError
    raise ValidationError
  end

  def checksum(text)
    raise ValidationError unless bounded?(text, 131_072)

    bytes = Base64.strict_decode64(text)
    raise ValidationError unless bytes.bytesize.between?(32, 98_304)

    Digest::SHA256.hexdigest(bytes)
  rescue ArgumentError
    raise ValidationError
  end

  private

  def bounded?(text, max)
    text.is_a?(String) && text.bytesize.between?(1, max)
  end

  def validate!(claims)
    raise ValidationError unless claims.is_a?(Hash) && claims.keys.sort == FIELDS.sort

    identity = { 'iss' => 'R08', 'aud' => 'R21', 'sub' => @actor, 'tenant_id' => @tenant, 'purpose' => PURPOSE }
    raise ForbiddenError unless claims.slice(*identity.keys) == identity
    raise ValidationError unless claims['vault_id'].is_a?(String) && UUID.match?(claims['vault_id'])

    validate_times!(claims)
  end

  def validate_times!(claims)
    valid = %w[epoch version iat exp].all? do |key|
      claims[key].is_a?(Integer) && claims[key].between?(1, 9_223_372_036_854_775_807)
    end
    raise ValidationError unless valid

    now = Time.current.to_i
    raise ForbiddenError unless claims['iat'] <= now && claims['exp'] > now && claims['exp'] - claims['iat'] <= 300
  end

  def public_key
    key = OpenSSL::PKey.read(ENV.fetch('CHARTWEBPREM_R08_SIGNING_PUBLIC_KEY'))
    raise CircuitOpenError unless key.is_a?(OpenSSL::PKey::RSA) && !key.private? && key.n.num_bits >= 2048

    key
  rescue KeyError, OpenSSL::PKey::PKeyError, ArgumentError
    raise CircuitOpenError
  end
end
