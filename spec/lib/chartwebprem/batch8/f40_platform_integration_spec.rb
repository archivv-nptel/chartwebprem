# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch8/f40_platform_integration'

RSpec.describe Chartwebprem::Batch8::F40PlatformIntegration do
  let(:tmpdir) { Dir.mktmpdir('r21_f40_spec') }
  let(:sqlite_path) { File.join(tmpdir, 'f40.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: sqlite_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after do
    FileUtils.rm_rf(tmpdir)
  end

  it 'validates allowed siblings and preserves standalone_guaranteed invariant' do
    res = service.create_bridge(
      tenant_id: 'tenant-a',
      actor_id: 'user-1',
      target_platform: 'meridian-revenue-os',
      linked_siblings: %w[R35 R12 R20],
      sdk_version: '1.2.0'
    )

    payload = res[:record][:payload]
    expect(res[:feature_id]).to eq('R21-F40')
    expect(res[:entity_key]).to eq('chartwebprem_platform_bridges_f40')
    expect(payload['contract_version']).to eq('contracts.platform.sdk.v1')
    expect(payload['linked_siblings']).to eq(%w[R12 R20 R35])
    expect(payload['active_siblings']).to eq(%w[R12 R20 R35])
    expect(payload['standalone_guaranteed']).to be(true)
    expect(payload['degraded_mode']).to be(false)
    expect(payload['bridge_sha256']).to match(/\A[0-9a-f]{64}\z/)
    expect(res[:event]['specversion']).to eq('1.0')
    expect(res[:event]['type']).to eq('com.meridian.r21.platform_integration.v1')
  end

  it 'rejects unknown sibling repositories with ArgumentError' do
    expect do
      service.create_bridge(
        tenant_id: 'tenant-a',
        actor_id: 'user-1',
        target_platform: 'meridian-revenue-os',
        linked_siblings: %w[R12 R99],
        sdk_version: '1.0.0'
      )
    end.to raise_error(ArgumentError, /R99/)
  end

  it 'detaches sibling webhooks in tenant degraded mode while keeping standalone_guaranteed true' do
    degraded_registry.set('tenant-degraded', true)

    res = service.create_bridge(
      tenant_id: 'tenant-degraded',
      actor_id: 'user-1',
      target_platform: 'meridian-revenue-os',
      linked_siblings: %w[R12 R18],
      sdk_version: '1.1.0'
    )

    payload = res[:record][:payload]
    expect(payload['linked_siblings']).to eq(%w[R12 R18])
    expect(payload['active_siblings']).to eq([])
    expect(payload['degraded_mode']).to be(true)
    expect(payload['standalone_guaranteed']).to be(true)

    healthy = service.create_bridge(
      tenant_id: 'tenant-healthy',
      actor_id: 'user-2',
      target_platform: 'meridian-revenue-os',
      linked_siblings: %w[R12 R18],
      sdk_version: '1.1.0'
    )
    expect(healthy[:record][:payload]['active_siblings']).to eq(%w[R12 R18])
    expect(healthy[:record][:payload]['degraded_mode']).to be(false)
  end

  it 'replays identical record on Idempotency-Key reuse' do
    first = service.create_bridge(
      tenant_id: 'tenant-a',
      actor_id: 'user-1',
      target_platform: 'meridian-revenue-os',
      linked_siblings: %w[R22],
      sdk_version: '1.0.0',
      idempotency_key: 'idem-f40-001'
    )
    second = service.create_bridge(
      tenant_id: 'tenant-a',
      actor_id: 'user-1',
      target_platform: 'meridian-revenue-os',
      linked_siblings: %w[R22],
      sdk_version: '1.0.0',
      idempotency_key: 'idem-f40-001'
    )

    expect(second[:record][:id]).to eq(first[:record][:id])
    expect(service.list_bridges(tenant_id: 'tenant-a').length).to eq(1)
  end

  it 'enforces optimistic locking with ConflictError on stale expected_version' do
    created = service.create_bridge(
      tenant_id: 'tenant-a',
      actor_id: 'user-1',
      target_platform: 'meridian-revenue-os',
      linked_siblings: %w[R12],
      sdk_version: '1.0.0'
    )
    id = created[:record][:id]

    updated = service.update_bridge(
      tenant_id: 'tenant-a',
      actor_id: 'user-1',
      id: id,
      expected_version: 1,
      sdk_version: '1.1.0'
    )
    expect(updated[:record][:version]).to eq(2)
    expect(updated[:record][:payload]['sdk_version']).to eq('1.1.0')

    expect do
      service.update_bridge(
        tenant_id: 'tenant-a',
        actor_id: 'user-1',
        id: id,
        expected_version: 1,
        sdk_version: '2.0.0'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)
  end

  it 'enforces cross-tenant isolation with NotFoundError' do
    created = service.create_bridge(
      tenant_id: 'tenant-a',
      actor_id: 'user-1',
      target_platform: 'meridian-revenue-os',
      linked_siblings: %w[R26],
      sdk_version: '1.0.0'
    )
    id = created[:record][:id]

    expect { service.get_bridge(tenant_id: 'tenant-b', id: id) }
      .to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
    expect do
      service.update_bridge(tenant_id: 'tenant-b', actor_id: 'user-2', id: id, expected_version: 1, sdk_version: '2.0.0')
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
    expect { service.delete_bridge(tenant_id: 'tenant-b', id: id) }
      .to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
  end

  it 'never refunds immutable usage ledger on delete' do
    created = service.create_bridge(
      tenant_id: 'tenant-a',
      actor_id: 'user-1',
      target_platform: 'meridian-revenue-os',
      linked_siblings: %w[R30],
      sdk_version: '1.0.0'
    )
    id = created[:record][:id]
    expect(service.total_usage(tenant_id: 'tenant-a')).to eq(1)

    deleted = service.delete_bridge(tenant_id: 'tenant-a', id: id)
    expect(deleted[:deleted]).to be(true)
    expect(service.total_usage(tenant_id: 'tenant-a')).to eq(1)
  end
end
