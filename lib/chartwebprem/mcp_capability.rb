class Chartwebprem::McpCapability
  class Denied < StandardError; end

  def initialize(tenant, actor)
    @scope = { 'iss' => 'R22', 'aud' => 'R38', 'sub' => actor.to_s, 'tenant_id' => tenant.to_s,
               'contract' => 'contracts.mcp.gateway.v1' }
  end

  def authorize!(token, action, resource)
    raise Denied unless token.is_a?(String) && token.bytesize.between?(1, 8192)

    claims = JWT.decode(token, public_key, true, algorithm: 'RS256').first
    expected = @scope.merge('scope' => action, 'resource' => resource)
    raise Denied unless claims.is_a?(Hash) && claims.slice(*expected.keys) == expected

    check_lifetime!(claims)
  rescue JWT::DecodeError
    raise Denied
  end

  private

  def check_lifetime!(claims)
    issued = claims['iat']
    expiry = claims['exp']
    now = Time.current.to_i
    raise Denied unless issued.is_a?(Integer) && expiry.is_a?(Integer)
    raise Denied unless issued <= now && now < expiry && expiry - issued <= 300
  end

  def public_key
    key = OpenSSL::PKey.read(ENV.fetch('CHARTWEBPREM_MCP_R22_PUBLIC_KEY', ''))
    raise Chartwebprem::McpCatalog::Unavailable unless key.is_a?(OpenSSL::PKey::RSA) && !key.private? && key.n.num_bits >= 2048

    key
  rescue OpenSSL::PKey::PKeyError, ArgumentError
    raise Chartwebprem::McpCatalog::Unavailable
  end
end
