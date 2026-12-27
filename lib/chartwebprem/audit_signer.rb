# frozen_string_literal: true

# Keep historical verification keys out of session authentication. A key ID
# selects a verifier but never a writer. Existing bare HMACs remain readable.
class Chartwebprem::AuditSigner
  MAX_RETIRED_KEYS = 16
  class InvalidKeyring < StandardError; end

  def initialize(current:, retired: [])
    raise InvalidKeyring unless retired.is_a?(Array) && retired.size <= MAX_RETIRED_KEYS

    secrets = [current, *retired]
    raise InvalidKeyring unless secrets.all? { |key| key.is_a?(String) && key.strip.bytesize >= Chartwebprem::AuthGuard::MIN_SECRET_BYTES }

    @keys = secrets.index_by { |key| Digest::SHA256.hexdigest(key)[0, 24] }
    raise InvalidKeyring unless @keys.size == secrets.size

    @active = @keys.keys.first
  end

  def sign(digest)
    "v1:#{@active}:#{mac(@keys.fetch(@active), digest)}"
  end

  def valid?(digest, signature)
    return false unless signature.is_a?(String)

    return @keys.each_value.any? { |key| Chartwebprem::AuthGuard.secure_compare(mac(key, digest), signature) } if signature.match?(/\A[0-9a-f]{64}\z/)

    version, key_id, value = signature.split(':', 3)
    return false unless version == 'v1' && @keys.key?(key_id)

    Chartwebprem::AuthGuard.secure_compare(mac(@keys.fetch(key_id), digest), value)
  end

  private

  def mac(key, digest)
    Chartwebprem::RuntimePrimitives.hmac_sha256(key, digest)
  end
end
