class Chartwebprem::SdkAuthorization
  include Chartwebprem::RuntimePrimitives
  TOKEN = /\ABearer cwp_v1_([0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})\.([0-9a-f]{64})\z/

  def initialize(header, account_id)
    parts = TOKEN.match(header.to_s)
    raise AuthorizationError unless parts

    @tenant = account_id
    @id = parts[1]
    @digest = Digest::SHA256.hexdigest(parts[2])
  end

  def verify(scope)
    row = Chartwebprem::StateRecord.find_by(id: @id, tenant_id: @tenant, feature_id: 'operations.R21-F16', status: 'active')
    raise AuthorizationError unless row && valid?(row.payload)
    raise ForbiddenError unless row.payload.fetch('scopes').include?(scope)
    raise ForbiddenError unless AccountUser.administrator.exists?(account_id: @tenant, user_id: row.created_by)

    row
  end

  private

  def valid?(payload)
    return false unless payload['frozen_spec_version'] == '1.0.0' && payload.fetch('expires_at', 0) > Time.current.to_i

    credential = Chartwebprem::SdkCredential.find_by(tenant_id: @tenant, state_id: @id)
    credential&.expires_at&.future? && ActiveSupport::SecurityUtils.secure_compare(@digest, credential.token_sha256)
  end
end
