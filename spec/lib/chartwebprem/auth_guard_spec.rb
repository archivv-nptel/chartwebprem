# frozen_string_literal: true

require 'digest'
require_relative '../../../lib/chartwebprem/auth_guard'

RSpec.describe Chartwebprem::AuthGuard do
  let(:valid_secret) { 'a' * 48 }
  let(:valid_token) { 'cw_live_token_9f8e7d6c5b4a' }
  let(:valid_token_sha) { Digest::SHA256.hexdigest(valid_token) }

  let(:token_store) do
    {
      valid_token_sha => { actor_id: 'user-42', tenant_id: 'acct-100' }
    }
  end

  let(:memberships) do
    {
      %w[user-42 acct-100] => { actor_id: 'user-42', tenant_id: 'acct-100', roles: ['administrator'] },
      %w[user-viewer acct-100] => { actor_id: 'user-viewer', tenant_id: 'acct-100', roles: ['viewer'] },
      %w[user-norole acct-100] => { actor_id: 'user-norole', tenant_id: 'acct-100', roles: [] }
    }
  end

  let(:guard) do
    described_class.new(
      token_lookup: ->(token_sha256:, **) { token_store[token_sha256] },
      membership_lookup: ->(actor_id:, tenant_id:) { memberships[[actor_id.to_s, tenant_id.to_s]] },
      signing_secret_provider: -> { valid_secret }
    )
  end

  it 'authenticates a valid Bearer API token backed by DB lookup and sets Cache-Control: no-store' do
    res = guard.authenticate(
      headers: { 'Authorization' => "Bearer #{valid_token}" },
      required_permission: 'write',
      requested_tenant_id: 'acct-100'
    )

    expect(res.ok).to be(true)
    expect(res.status).to eq(200)
    expect(res.principal.tenant_id).to eq('acct-100')
    expect(res.principal.actor_id).to eq('user-42')
    expect(res.headers['Cache-Control']).to eq('no-store')
  end

  it 'returns 401 when only spoofable identity/role headers are supplied without valid credentials' do
    res = guard.authenticate(
      headers: {
        'x-tenant-id' => 'acct-100',
        'x-actor-id' => 'user-42',
        'x-actor-roles' => 'administrator',
        'x-actor-permissions' => 'admin,write,delete'
      },
      required_permission: 'read'
    )

    expect(res.ok).to be(false)
    expect(res.status).to eq(401)
    expect(res.headers['Cache-Control']).to eq('no-store')
  end

  it 'returns 403 on cross-tenant access attempt even with valid admin token' do
    res = guard.authenticate(
      headers: { 'Authorization' => "Bearer #{valid_token}" },
      required_permission: 'read',
      requested_tenant_id: 'acct-999'
    )

    expect(res.ok).to be(false)
    expect(res.status).to eq(403)
    expect(res.error_code).to eq('cross_tenant_forbidden')
  end

  it 'returns 403 when x-tenant-id header mismatches verified credential tenant' do
    res = guard.authenticate(
      headers: {
        'Authorization' => "Bearer #{valid_token}",
        'x-tenant-id' => 'acct-other'
      },
      required_permission: 'read'
    )

    expect(res.ok).to be(false)
    expect(res.status).to eq(403)
    expect(res.error_code).to eq('tenant_header_mismatch')
  end

  it 'returns 403 when viewer attempts write operation even if x-actor-roles spoofs admin' do
    token = guard.issue_signed_session_token(tenant_id: 'acct-100', actor_id: 'user-viewer', roles: ['viewer'])
    res = guard.authenticate(
      headers: {
        'Authorization' => "Bearer #{token}",
        'x-actor-roles' => 'administrator'
      },
      required_permission: 'write',
      requested_tenant_id: 'acct-100'
    )

    expect(res.ok).to be(false)
    expect(res.status).to eq(403)
    expect(res.error_code).to eq('insufficient_role')
  end

  it 'returns 403 when principal has empty roles in DB membership' do
    token = guard.issue_signed_session_token(tenant_id: 'acct-100', actor_id: 'user-norole', roles: [])
    res = guard.authenticate(
      headers: { 'Authorization' => "Bearer #{token}" },
      required_permission: 'read'
    )

    expect(res.ok).to be(false)
    expect(res.status).to eq(403)
    expect(res.error_code).to eq('forbidden_empty_roles')
  end

  it 'returns 401 when signed session token is tampered or expired' do
    token = guard.issue_signed_session_token(tenant_id: 'acct-100', actor_id: 'user-42', roles: ['administrator'])
    tampered = "#{token[0..-2]}#{token[-1] == 'a' ? 'b' : 'a'}"

    res = guard.authenticate(headers: { 'Authorization' => "Bearer #{tampered}" })
    expect(res.ok).to be(false)
    expect(res.status).to eq(401)

    expired = guard.issue_signed_session_token(
      tenant_id: 'acct-100', actor_id: 'user-42', roles: ['administrator'], expires_in: -10
    )
    res_exp = guard.authenticate(headers: { 'Authorization' => "Bearer #{expired}" })
    expect(res_exp.ok).to be(false)
    expect(res_exp.status).to eq(401)
  end

  it 'fails closed when signing secret is missing or shorter than 32 bytes' do
    weak_guard = described_class.new(
      token_lookup: ->(**) {},
      membership_lookup: ->(**) {},
      signing_secret_provider: -> { 'short-secret' }
    )

    expect { weak_guard.validated_signing_secret! }.to raise_error(ArgumentError, /at least 32 bytes/)
  end
end
