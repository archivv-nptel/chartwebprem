# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch15/f72_rebac_custom_roles'

RSpec.describe Chartwebprem::Batch15::F72RebacCustomRoles do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f72_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'creates a regional ReBAC role with immutable SOC2 SHA-256 audit hash and CloudEvents 1.0 envelope' do
    regions = %w[eu-west us-east]
    scopes = %w[tickets:read audit:export]
    expected_sha = Digest::SHA256.hexdigest("acct-1:EU Tier2 Lead:#{regions.sort.join(',')}:#{scopes.sort.join(',')}")

    created = service.create_role(
      tenant_id: 'acct-1',
      actor_id: 'admin-1',
      role_name: 'EU Tier2 Lead',
      role_template: 'tier2_specialist',
      assigned_regions: regions,
      allowed_scopes: scopes
    )

    payload = created[:record][:payload]
    expect(created[:feature_id]).to eq('R21-F72')
    expect(created[:entity_key]).to eq('chartwebprem_rebac_policies_f72')
    expect(payload['contract_version']).to eq('internal.core.v1')
    expect(payload['role_name']).to eq('EU Tier2 Lead')
    expect(payload['role_template']).to eq('tier2_specialist')
    expect(payload['assigned_regions']).to eq(regions)
    expect(payload['allowed_scopes']).to eq(scopes)
    expect(payload['audit_sha256']).to eq(expected_sha)
    expect(payload['enforcement_mode']).to eq('r22_rebac_live')
    expect(payload['degraded_mode']).to be(false)
    expect(created[:event]['specversion']).to eq('1.0')
    expect(created[:event]['type']).to eq(described_class::EVENT_TYPE)
  end

  it 'rejects blank role_name, invalid role_template, empty assigned_regions, and empty allowed_scopes' do
    expect do
      service.create_role(
        tenant_id: 'acct-1', actor_id: 'admin-1', role_name: '   ',
        role_template: 'custom', assigned_regions: %w[us-east], allowed_scopes: %w[tickets:read]
      )
    end.to raise_error(ArgumentError, /role_name/)

    expect do
      service.create_role(
        tenant_id: 'acct-1', actor_id: 'admin-1', role_name: 'Bad Role',
        role_template: 'super_admin', assigned_regions: %w[us-east], allowed_scopes: %w[tickets:read]
      )
    end.to raise_error(ArgumentError, /role_template/)

    [[], ['   '], 'us-east'].each do |invalid_regions|
      expect do
        service.create_role(
          tenant_id: 'acct-1', actor_id: 'admin-1', role_name: 'Regional Role',
          role_template: 'bpo_regional', assigned_regions: invalid_regions, allowed_scopes: %w[tickets:read]
        )
      end.to raise_error(ArgumentError, /assigned_regions/)
    end

    expect do
      service.create_role(
        tenant_id: 'acct-1', actor_id: 'admin-1', role_name: 'Empty Scopes',
        role_template: 'auditor_readonly', assigned_regions: %w[ap-south], allowed_scopes: []
      )
    end.to raise_error(ArgumentError, /allowed_scopes/)
  end

  it 'enforces degraded-mode readonly, idempotency, locking, tenant isolation, and immutable usage ledger' do
    degraded_registry.set('acct-deg', true)
    degraded = service.create_role(
      tenant_id: 'acct-deg', actor_id: 'admin-1', role_name: 'Emergency Auditor',
      role_template: 'auditor_readonly', assigned_regions: %w[eu-central], allowed_scopes: %w[audit:read]
    )
    expect(degraded[:record][:payload]['enforcement_mode']).to eq('deny_by_default_readonly')
    expect(degraded[:record][:payload]['degraded_mode']).to be(true)

    first = service.create_role(
      tenant_id: 'acct-1', actor_id: 'admin-1', role_name: 'BPO APAC',
      role_template: 'bpo_regional', assigned_regions: %w[ap-south],
      allowed_scopes: %w[tickets:read], idempotency_key: 'idem-f72-1'
    )
    replay = service.create_role(
      tenant_id: 'acct-1', actor_id: 'admin-1', role_name: 'BPO APAC',
      role_template: 'bpo_regional', assigned_regions: %w[ap-south],
      allowed_scopes: %w[tickets:read], idempotency_key: 'idem-f72-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_role(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.update_role(
        tenant_id: 'acct-1', actor_id: 'admin-1', id: first[:record][:id],
        expected_version: 9, allowed_scopes: %w[tickets:read tickets:write]
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    updated = service.update_role(
      tenant_id: 'acct-1', actor_id: 'admin-1', id: first[:record][:id],
      expected_version: first[:record][:version],
      assigned_regions: %w[ap-south ap-east],
      allowed_scopes: %w[tickets:read tickets:write]
    )
    expected_sha = Digest::SHA256.hexdigest('acct-1:BPO APAC:ap-east,ap-south:tickets:read,tickets:write')
    expect(updated[:record][:payload]['audit_sha256']).to eq(expected_sha)
    expect(service.list_roles(tenant_id: 'acct-1').length).to eq(1)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_role(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)

    expect do
      service.get_role(tenant_id: 'acct-1', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
  end
end
