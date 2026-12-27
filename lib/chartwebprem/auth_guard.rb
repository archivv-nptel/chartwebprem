# frozen_string_literal: true

require 'base64'
require 'digest'
require 'json'
require 'openssl'
require_relative '../chartwebprem'

# Centralized fail-closed server-side authentication, tenant isolation, and RBAC guard.
# Never trusts raw spoofable identity/role headers (x-tenant-id, x-actor-id,
# x-actor-roles, x-actor-permissions).
class Chartwebprem::AuthGuard
  SPOOFABLE_HEADERS = %w[
    x-tenant-id
    x-actor-id
    x-actor-roles
    x-actor-permissions
  ].freeze

  ROLE_PERMISSIONS = {
    'administrator' => %w[read write admin manage_degraded delete].freeze,
    'admin' => %w[read write admin manage_degraded delete].freeze,
    'operator' => %w[read write manage_degraded].freeze,
    'agent' => %w[read write].freeze,
    'viewer' => %w[read].freeze
  }.freeze

  MIN_SECRET_BYTES = 32
  BASE_HEADERS = { 'Cache-Control' => 'no-store', 'Pragma' => 'no-cache' }.freeze

  AuthResult = Struct.new(:ok, :status, :error_code, :message, :principal, :headers, keyword_init: true)
  Principal = Struct.new(:tenant_id, :actor_id, :roles, :permissions, :auth_method, keyword_init: true)

  def initialize(token_lookup:, membership_lookup:, signing_secret_provider: nil)
    @token_lookup = token_lookup
    @membership_lookup = membership_lookup
    @signing_secret_provider = signing_secret_provider || method(:default_signing_secret)
  end

  def authenticate(headers:, required_permission: 'read', requested_tenant_id: nil)
    normalized = normalize_headers(headers)
    credential = extract_credential(normalized)
    return fail_result(401, 'unauthorized', 'Missing verified authentication credentials') if credential.nil?

    principal = resolve_principal(credential)
    return fail_result(401, 'unauthorized', 'Invalid or expired authentication credentials') if principal.nil?

    authorize(principal, normalized, requested_tenant_id, required_permission)
  end

  # Devise and AccessTokenAuthHelper have already verified this request.
  # Re-read the exact membership to apply the same authorization policy.
  def authorize_member(headers:, membership:, required_permission:)
    return fail_result(401, 'unauthorized', 'Missing membership') unless membership

    principal = build_principal(membership.user_id, membership.account_id, 'chatwoot')
    return fail_result(403, 'forbidden', 'Membership no longer available') unless principal

    authorize(principal, normalize_headers(headers), membership.account_id, required_permission)
  end

  def issue_signed_session_token(tenant_id:, actor_id:, roles:, expires_in: 3600, now: Time.now.utc)
    secret = validated_signing_secret!
    payload = {
      'tenant_id' => tenant_id.to_s,
      'actor_id' => actor_id.to_s,
      'roles' => Array(roles).map(&:to_s),
      'exp' => now.to_i + expires_in.to_i
    }
    encoded = Base64.urlsafe_encode64(JSON.generate(payload), padding: false)
    sig = OpenSSL::HMAC.hexdigest('SHA256', secret, encoded)
    "cw_sess_#{encoded}.#{sig}"
  end

  def validated_signing_secret!
    secret = @signing_secret_provider.call.to_s
    raise ArgumentError, 'CHARTWEBPREM_SIGNING_SECRET must be at least 32 bytes' if secret.bytesize < MIN_SECRET_BYTES

    secret
  end

  def self.secure_compare(left, right)
    return false unless left.is_a?(String) && right.is_a?(String)
    return false unless left.bytesize == right.bytesize

    OpenSSL.fixed_length_secure_compare(left, right)
  rescue StandardError
    false
  end

  private

  def authorize(principal, headers, tenant_id, permission)
    error = enforce_policy(principal, headers, tenant_id, permission)
    error || AuthResult.new(ok: true, status: 200, principal: principal, headers: BASE_HEADERS.dup)
  end

  def default_signing_secret
    ENV['CHARTWEBPREM_SIGNING_SECRET'].to_s
  end

  def enforce_policy(principal, normalized, requested_tenant_id, required_permission)
    return fail_result(403, 'forbidden_empty_roles', 'Principal has no assigned roles') if Array(principal.roles).empty?

    tenant_mismatch = mismatch_error(normalized['x-tenant-id'], principal.tenant_id, 'tenant_header_mismatch', 'Header tenant mismatch')
    return tenant_mismatch if tenant_mismatch

    cross_tenant = mismatch_error(requested_tenant_id, principal.tenant_id, 'cross_tenant_forbidden', 'Cross-tenant access denied')
    return cross_tenant if cross_tenant

    actor_mismatch = mismatch_error(normalized['x-actor-id'], principal.actor_id, 'actor_header_mismatch', 'Header actor mismatch')
    return actor_mismatch if actor_mismatch

    return nil if authorized_for?(principal, required_permission)

    fail_result(403, 'insufficient_role', "Missing required permission: #{required_permission}")
  end

  def mismatch_error(candidate, expected, code, message)
    val = candidate.to_s.strip
    return nil if val.empty? || val == expected.to_s

    fail_result(403, code, message)
  end

  def normalize_headers(raw_headers)
    return {} unless raw_headers.respond_to?(:each)

    result = {}
    raw_headers.each do |key, value|
      norm_key = key.to_s.downcase.sub(/^http_/, '').tr('_', '-')
      result[norm_key] = value.to_s.strip if SPOOFABLE_HEADERS.include?(norm_key) || %w[authorization api-access-token].include?(norm_key)
    end
    result
  end

  def extract_credential(headers)
    auth = headers['authorization'].to_s
    if auth.downcase.start_with?('bearer ')
      token = auth[7..].to_s.strip
      return nil if token.empty?

      return { type: token.start_with?('cw_sess_') ? :signed_session : :api_token, token: token }
    end

    legacy = headers['api-access-token'].to_s
    return { type: :api_token, token: legacy } unless legacy.empty?

    nil
  end

  def resolve_principal(credential)
    case credential[:type]
    when :signed_session
      verify_signed_session(credential[:token])
    when :api_token
      verify_api_token(credential[:token])
    end
  end

  def verify_api_token(raw_token)
    record = @token_lookup.call(raw_token: raw_token, token_sha256: Digest::SHA256.hexdigest(raw_token))
    return nil unless record

    build_principal(record[:actor_id], record[:tenant_id], 'api_token')
  end

  def verify_signed_session(token)
    payload = decode_signed_session(token)
    return nil unless payload
    return nil if payload['exp'].to_i <= Time.now.utc.to_i

    build_principal(payload['actor_id'], payload['tenant_id'], 'signed_session')
  rescue ArgumentError, JSON::ParserError
    nil
  end

  def decode_signed_session(token)
    secret = @signing_secret_provider.call.to_s
    return nil if secret.bytesize < MIN_SECRET_BYTES

    encoded, sig = token.sub(/^cw_sess_/, '').split('.', 2)
    return nil if encoded.to_s.empty? || sig.to_s.empty?

    expected_sig = OpenSSL::HMAC.hexdigest('SHA256', secret, encoded)
    return nil unless self.class.secure_compare(sig, expected_sig)

    JSON.parse(Base64.urlsafe_decode64(encoded))
  end

  def build_principal(actor_id, tenant_id, auth_method)
    membership = @membership_lookup.call(actor_id: actor_id, tenant_id: tenant_id)
    return nil unless membership
    return nil unless membership[:actor_id].to_s == actor_id.to_s && membership[:tenant_id].to_s == tenant_id.to_s

    roles = Array(membership[:roles]).map { |r| r.to_s.downcase }.reject(&:empty?).uniq
    Principal.new(
      tenant_id: membership[:tenant_id].to_s,
      actor_id: membership[:actor_id].to_s,
      roles: roles,
      permissions: derive_permissions(roles, membership[:permissions]),
      auth_method: auth_method
    )
  end

  def derive_permissions(roles, explicit_permissions)
    derived = roles.flat_map { |role| ROLE_PERMISSIONS.fetch(role, []) }
    (derived + Array(explicit_permissions).map(&:to_s)).uniq
  end

  def authorized_for?(principal, required_permission)
    return true if required_permission.nil? || required_permission.to_s.empty?

    principal.permissions.include?(required_permission.to_s)
  end

  def fail_result(status, code, message)
    AuthResult.new(ok: false, status: status, error_code: code, message: message, principal: nil, headers: BASE_HEADERS.dup)
  end
end
