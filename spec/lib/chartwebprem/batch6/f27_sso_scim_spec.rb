# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/batch6/f27_sso_scim'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'

RSpec.describe Chartwebprem::Batch6::F27SsoScim do
  let(:tmpdir) { Dir.mktmpdir('chartwebprem-f27-') }
  let(:sqlite_path) { File.join(tmpdir, 'f27_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: sqlite_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }
  let(:tenant_a) { 'tenant-alpha' }
  let(:tenant_b) { 'tenant-beta' }

  after { FileUtils.rm_rf(tmpdir) }

  describe '#map_scim_groups' do
    it 'produces deterministic ReBAC tuples sorted by group and role' do
      tuples = service.map_scim_groups(
        tenant_id: tenant_a,
        group_mappings: { 'eng' => 'editor', 'admins' => 'owner' }
      )
      expect(tuples).to eq([
                             "tenant:#{tenant_a}#role_owner@group:admins",
                             "tenant:#{tenant_a}#role_editor@group:eng"
                           ])
    end
  end

  describe 'CRUD lifecycle and immutable audit chain' do
    it 'chains SHA-256 audit entries across create and update and detects tampering' do
      created = service.create_sync(
        tenant_id: tenant_a,
        actor_id: 'admin-1',
        provider: 'saml2',
        issuer: 'https://idp.example.com/saml',
        group_mappings: { 'eng' => 'viewer' },
        external_id: 'scim-001'
      )

      expect(created[:feature_id]).to eq('R21-F27')
      expect(created[:entity_key]).to eq('chartwebprem_enterprise_scim_sync_f27')
      expect(created[:event]['specversion']).to eq('1.0')
      expect(created[:event]['type']).to eq(described_class::EVENT_TYPE)
      expect(created[:record][:version]).to eq(1)

      sync_id = created[:record][:id]
      updated = service.update_sync(
        tenant_id: tenant_a,
        actor_id: 'admin-2',
        id: sync_id,
        expected_version: 1,
        provider: 'oidc',
        group_mappings: { 'eng' => 'editor', 'sec' => 'auditor' }
      )

      chain = updated[:record][:payload]['audit_chain']
      expect(chain.length).to eq(2)
      expect(chain[0]['prev_hash']).to eq(described_class::GENESIS_HASH)
      expect(chain[1]['prev_hash']).to eq(chain[0]['entry_hash'])
      expect(service.verify_audit_chain(chain)).to be(true)

      tampered = chain.map(&:dup)
      tampered[1]['action'] = 'forged_action'
      expect(service.verify_audit_chain(tampered)).to be(false)

      listed = service.list_syncs(tenant_id: tenant_a)
      expect(listed.length).to eq(1)
      expect(listed.first[:payload]['provider']).to eq('oidc')
    end

    it 'rejects unsupported providers with ArgumentError' do
      expect do
        service.create_sync(
          tenant_id: tenant_a,
          actor_id: 'admin-1',
          provider: 'ldap_legacy',
          issuer: 'https://idp.example.com'
        )
      end.to raise_error(ArgumentError, /Unsupported SSO provider/)
    end

    it 'blocks create_sync and update_sync when tenant is in degraded mode' do
      created = service.create_sync(
        tenant_id: tenant_a,
        actor_id: 'admin-1',
        provider: 'oidc',
        issuer: 'https://idp.example.com/oidc'
      )

      degraded_registry.set(tenant_a, true)

      expect do
        service.create_sync(
          tenant_id: tenant_a,
          actor_id: 'admin-1',
          provider: 'oidc',
          issuer: 'https://idp.example.com/oidc'
        )
      end.to raise_error(Chartwebprem::RuntimePrimitives::CircuitOpenError)

      expect do
        service.update_sync(
          tenant_id: tenant_a,
          actor_id: 'admin-1',
          id: created[:record][:id],
          expected_version: 1,
          provider: 'saml2'
        )
      end.to raise_error(Chartwebprem::RuntimePrimitives::CircuitOpenError)
    end

    it 'replays idempotent creates with the same Idempotency-Key' do
      first = service.create_sync(
        tenant_id: tenant_a,
        actor_id: 'admin-1',
        provider: 'saml2',
        issuer: 'https://idp.example.com/saml',
        idempotency_key: 'idem-f27-1'
      )
      second = service.create_sync(
        tenant_id: tenant_a,
        actor_id: 'admin-1',
        provider: 'saml2',
        issuer: 'https://idp.example.com/saml',
        idempotency_key: 'idem-f27-1'
      )
      expect(second[:record][:id]).to eq(first[:record][:id])
    end

    it 'raises ConflictError on stale expected_version' do
      created = service.create_sync(
        tenant_id: tenant_a,
        actor_id: 'admin-1',
        provider: 'oidc',
        issuer: 'https://idp.example.com/oidc'
      )
      expect do
        service.update_sync(
          tenant_id: tenant_a,
          actor_id: 'admin-1',
          id: created[:record][:id],
          expected_version: 99,
          provider: 'saml2'
        )
      end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)
    end

    it 'enforces cross-tenant isolation with NotFoundError' do
      created = service.create_sync(
        tenant_id: tenant_a,
        actor_id: 'admin-1',
        provider: 'oidc',
        issuer: 'https://idp.example.com/oidc'
      )
      expect do
        service.get_sync(tenant_id: tenant_b, id: created[:record][:id])
      end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
    end

    it 'never refunds immutable usage ledger on delete_sync' do
      created = service.create_sync(
        tenant_id: tenant_a,
        actor_id: 'admin-1',
        provider: 'oidc',
        issuer: 'https://idp.example.com/oidc'
      )
      usage_before = service.total_usage(tenant_id: tenant_a)
      expect(usage_before).to eq(1)

      deleted = service.delete_sync(tenant_id: tenant_a, id: created[:record][:id])
      expect(deleted[:deleted]).to be(true)
      expect(service.total_usage(tenant_id: tenant_a)).to eq(usage_before)
    end
  end
end
