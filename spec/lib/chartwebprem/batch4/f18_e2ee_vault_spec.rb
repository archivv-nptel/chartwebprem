# frozen_string_literal: true

require 'base64'
require 'fileutils'
require 'sqlite3'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch4/f18_e2ee_vault'

RSpec.describe Chartwebprem::Batch4::F18E2eeVault do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f18_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:master_secret) { ('a' * 32) + ('b' * 32) }
  let(:service) do
    described_class.new(
      repo: repo,
      signing_secret_provider: -> { master_secret },
      degraded_registry: degraded_registry
    )
  end

  after { FileUtils.rm_rf(tmpdir) }

  it 'encrypts with AES-256-GCM storing zero plaintext in SQLite and decrypts for authorized actors' do
    plaintext = 'sk_live_super_secret_token_987654321'
    res = service.create_secret(
      tenant_id: 'acct-1',
      actor_id: 'owner-1',
      secret_name: 'stripe_key',
      plaintext: plaintext,
      allowed_actors: ['auditor-1'],
      idempotency_key: 'idem-f18-1'
    )

    payload = res[:record][:payload]
    expect(payload['algorithm']).to eq('AES-256-GCM')
    expect(payload['ciphertext_b64']).not_to be_empty
    expect(payload['iv_b64']).not_to be_empty
    expect(payload['auth_tag_b64']).not_to be_empty
    expect(Base64.strict_decode64(payload['iv_b64']).bytesize).to eq(12)
    expect(payload['aad_sha256']).to match(/\A[0-9a-f]{64}\z/)
    expect(payload.key?('plaintext')).to be(false)
    expect(res[:event]['specversion']).to eq('1.0')
    expect(res[:event]['type']).to eq(described_class::EVENT_TYPE)

    raw_db = SQLite3::Database.new(db_path)
    raw_json = raw_db.get_first_value('SELECT payload_json FROM chartwebprem_feature_states WHERE id = ?', [res[:record][:id]])
    raw_db.close
    expect(raw_json).not_to include(plaintext)

    decrypted = service.decrypt_secret(tenant_id: 'acct-1', actor_id: 'auditor-1', id: res[:record][:id])
    expect(decrypted[:plaintext]).to eq(plaintext)
    expect(decrypted[:secret_name]).to eq('stripe_key')
  end

  it 'rejects unauthorized actors with ForbiddenError' do
    res = service.create_secret(
      tenant_id: 'acct-1',
      actor_id: 'owner-1',
      secret_name: 'api_key',
      plaintext: 'top-secret-value',
      allowed_actors: ['allowed-2']
    )

    expect do
      service.decrypt_secret(tenant_id: 'acct-1', actor_id: 'intruder-9', id: res[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::ForbiddenError)
  end

  it 'detects tampered ciphertext and tampered auth_tag via GCM authentication' do
    res = service.create_secret(
      tenant_id: 'acct-1',
      actor_id: 'owner-1',
      secret_name: 'webhook_secret',
      plaintext: 'whsec_1234567890'
    )
    id = res[:record][:id]
    payload = res[:record][:payload]

    ct_bytes = Base64.strict_decode64(payload['ciphertext_b64'])
    ct_bytes.setbyte(0, ct_bytes.getbyte(0) ^ 0xff)
    repo.update_state(
      tenant_id: 'acct-1',
      feature_id: described_class::FEATURE_ID,
      id: id,
      expected_version: 1,
      payload: payload.merge('ciphertext_b64' => Base64.strict_encode64(ct_bytes))
    )

    expect do
      service.decrypt_secret(tenant_id: 'acct-1', actor_id: 'owner-1', id: id)
    end.to raise_error(OpenSSL::Cipher::CipherError)

    tag_bytes = Base64.strict_decode64(payload['auth_tag_b64'])
    tag_bytes.setbyte(0, tag_bytes.getbyte(0) ^ 0xff)
    repo.update_state(
      tenant_id: 'acct-1',
      feature_id: described_class::FEATURE_ID,
      id: id,
      expected_version: 2,
      payload: payload.merge('auth_tag_b64' => Base64.strict_encode64(tag_bytes))
    )

    expect do
      service.decrypt_secret(tenant_id: 'acct-1', actor_id: 'owner-1', id: id)
    end.to raise_error(OpenSSL::Cipher::CipherError)
  end

  it 'fails closed when master secret is shorter than 32 bytes' do
    weak_service = described_class.new(repo: repo, signing_secret_provider: -> { 'too-short' })
    expect do
      weak_service.create_secret(
        tenant_id: 'acct-1',
        actor_id: 'owner-1',
        secret_name: 'k',
        plaintext: 'value'
      )
    end.to raise_error(ArgumentError, /32 bytes/)
  end

  it 'blocks decryption in degraded mode for the affected tenant only' do
    r1 = service.create_secret(tenant_id: 'acct-1', actor_id: 'u1', secret_name: 's1', plaintext: 'val-1')
    r2 = service.create_secret(tenant_id: 'acct-2', actor_id: 'u2', secret_name: 's2', plaintext: 'val-2')
    degraded_registry.set('acct-1', true)

    expect do
      service.decrypt_secret(tenant_id: 'acct-1', actor_id: 'u1', id: r1[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::CircuitOpenError, /degraded mode/)

    expect(service.decrypt_secret(tenant_id: 'acct-2', actor_id: 'u2', id: r2[:record][:id])[:plaintext]).to eq('val-2')
  end

  it 'enforces Idempotency-Key replay, optimistic locking, cross-tenant isolation, and immutable usage' do
    first = service.create_secret(
      tenant_id: 'acct-1',
      actor_id: 'owner-1',
      secret_name: 'db_pass',
      plaintext: 'v1-secret',
      idempotency_key: 'idem-k'
    )
    replay = service.create_secret(
      tenant_id: 'acct-1',
      actor_id: 'owner-1',
      secret_name: 'db_pass',
      plaintext: 'v1-secret',
      idempotency_key: 'idem-k'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_secret_metadata(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    updated = service.update_secret(
      tenant_id: 'acct-1',
      actor_id: 'owner-1',
      id: first[:record][:id],
      expected_version: 1,
      plaintext: 'v2-secret'
    )
    expect(updated[:record][:version]).to eq(2)
    expect(updated[:record][:payload]['iv_b64']).not_to eq(first[:record][:payload]['iv_b64'])
    expect(service.decrypt_secret(tenant_id: 'acct-1', actor_id: 'owner-1', id: first[:record][:id])[:plaintext]).to eq('v2-secret')

    expect do
      service.update_secret(
        tenant_id: 'acct-1',
        actor_id: 'owner-1',
        id: first[:record][:id],
        expected_version: 1,
        plaintext: 'stale-overwrite'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_secret(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
