# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch16/f78_sovereign_residency'

RSpec.describe Chartwebprem::Batch16::F78SovereignResidency do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f78_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'creates a sovereign residency policy with zero cross-border egress and CloudEvents 1.0 envelope' do
    created = service.create_policy(
      tenant_id: 'acct-1',
      actor_id: 'admin-1',
      data_residency_region: 'eu-central',
      requested_egress_region: 'eu-central',
      air_gapped: true
    )

    payload = created[:record][:payload]
    expect(created[:feature_id]).to eq('R21-F78')
    expect(created[:entity_key]).to eq('chartwebprem_sovereign_residencies_f78')
    expect(payload['contract_version']).to eq('internal.core.v1')
    expect(payload['data_residency_region']).to eq('eu-central')
    expect(payload['requested_egress_region']).to eq('eu-central')
    expect(payload['air_gapped']).to be(true)
    expect(payload['cross_border_egress_allowed']).to be(false)
    expect(payload['compliance_frameworks']).to eq(%w[GDPR DPDP IL4])
    expect(payload['llm_routing_mode']).to eq('sovereign_geo_sharded')
    expect(payload['degraded_mode']).to be(false)
    expect(created[:event]['specversion']).to eq('1.0')
    expect(created[:event]['type']).to eq(described_class::EVENT_TYPE)
  end

  it 'blocks cross-border egress and rejects unsupported regions' do
    expect do
      service.create_policy(
        tenant_id: 'acct-1',
        actor_id: 'admin-1',
        data_residency_region: 'in-mumbai',
        requested_egress_region: 'us-gov-il4'
      )
    end.to raise_error(
      Chartwebprem::RuntimePrimitives::AuthorizationError,
      'Cross-border egress blocked by sovereign residency policy'
    )

    expect do
      service.create_policy(
        tenant_id: 'acct-1',
        actor_id: 'admin-1',
        data_residency_region: 'us-east-99'
      )
    end.to raise_error(ArgumentError, /data_residency_region/)
  end

  it 'enforces degraded-mode airgap routing, idempotency, locking, tenant isolation, and immutable usage ledger' do
    degraded_registry.set('acct-deg', true)
    degraded = service.create_policy(
      tenant_id: 'acct-deg',
      actor_id: 'admin-1',
      data_residency_region: 'on-prem-airgap',
      air_gapped: true
    )
    expect(degraded[:record][:payload]['llm_routing_mode']).to eq('local_r38_airgap_only')
    expect(degraded[:record][:payload]['degraded_mode']).to be(true)

    first = service.create_policy(
      tenant_id: 'acct-1',
      actor_id: 'admin-1',
      data_residency_region: 'in-mumbai',
      idempotency_key: 'idem-f78-1'
    )
    replay = service.create_policy(
      tenant_id: 'acct-1',
      actor_id: 'admin-1',
      data_residency_region: 'in-mumbai',
      idempotency_key: 'idem-f78-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_policy(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.update_policy(
        tenant_id: 'acct-1',
        actor_id: 'admin-1',
        id: first[:record][:id],
        expected_version: 9,
        air_gapped: true
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    updated = service.update_policy(
      tenant_id: 'acct-1',
      actor_id: 'admin-1',
      id: first[:record][:id],
      expected_version: first[:record][:version],
      data_residency_region: 'us-gov-il4',
      air_gapped: true
    )
    expect(updated[:record][:payload]['data_residency_region']).to eq('us-gov-il4')
    expect(updated[:record][:payload]['air_gapped']).to be(true)
    expect(updated[:record][:payload]['cross_border_egress_allowed']).to be(false)
    expect(service.list_policies(tenant_id: 'acct-1').length).to eq(1)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_policy(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)

    expect do
      service.get_policy(tenant_id: 'acct-1', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
  end
end
