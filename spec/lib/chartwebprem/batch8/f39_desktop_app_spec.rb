# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/batch8/f39_desktop_app'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'

RSpec.describe Chartwebprem::Batch8::F39DesktopApp do
  let(:tmpdir) { Dir.mktmpdir('f39_desktop_app_spec') }
  let(:sqlite_path) { File.join(tmpdir, 'f39.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: sqlite_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }
  let(:tenant_a) { 'tenant-alpha' }
  let(:tenant_b) { 'tenant-beta' }

  after do
    FileUtils.rm_rf(tmpdir)
  end

  it 'registers a Tauri 2 SQLCipher desktop client and returns a CloudEvents 1.0 envelope' do
    result = service.register_client(
      tenant_id: tenant_a,
      actor_id: 'user-1',
      platform: 'macos',
      app_version: '2.1.0',
      sqlcipher_enabled: true,
      air_gapped_mode: false
    )

    expect(result[:feature_id]).to eq('R21-F39')
    expect(result[:entity_key]).to eq('chartwebprem_desktop_clients_f39')
    expect(result[:record][:payload]['contract_version']).to eq('contracts.desktop.shell.v1')
    expect(result[:record][:payload]['shell']).to eq('tauri2')
    expect(result[:record][:payload]['platform']).to eq('macos')
    expect(result[:record][:payload]['sqlcipher_enabled']).to be(true)
    expect(result[:record][:payload]['sync_status']).to eq('synced')
    expect(result[:record][:payload]['degraded_mode']).to be(false)
    expect(result[:record][:payload]['server_rev']).to eq(0)
    expect(result[:event]['specversion']).to eq('1.0')
    expect(result[:event]['type']).to eq('com.meridian.r21.native_desktop_application.v1')
  end

  it 'advances server_rev on clean delta reconciliation and detects stale client_rev conflict' do
    created = service.register_client(
      tenant_id: tenant_a,
      actor_id: 'user-1',
      platform: 'linux',
      app_version: '2.1.0',
      sqlcipher_enabled: true
    )
    client_id = created[:record][:id]

    clean = service.reconcile_delta(
      tenant_id: tenant_a,
      id: client_id,
      client_rev: 0,
      local_changes: [{ op: 'upsert', table: 'dashboards', row_id: 'd-1' }]
    )
    expect(clean[:conflict]).to be(false)
    expect(clean[:server_rev]).to eq(1)
    expect(clean[:delta_sha256]).to match(/\A[0-9a-f]{64}\z/)

    stale = service.reconcile_delta(
      tenant_id: tenant_a,
      id: client_id,
      client_rev: 0,
      local_changes: [{ op: 'upsert', table: 'dashboards', row_id: 'd-2' }]
    )
    expect(stale[:conflict]).to be(true)
    expect(stale[:server_rev]).to eq(1)
    expect(stale[:client_rev]).to eq(0)
  end

  it 'rejects unsupported platforms with ArgumentError' do
    expect do
      service.register_client(
        tenant_id: tenant_a,
        actor_id: 'user-1',
        platform: 'freebsd',
        app_version: '2.1.0'
      )
    end.to raise_error(ArgumentError, /Unsupported desktop platform/)
  end

  it 'sets local_offline_only and degraded_mode when tenant is degraded' do
    degraded_registry.set(tenant_a, true)

    created = service.register_client(
      tenant_id: tenant_a,
      actor_id: 'user-1',
      platform: 'windows',
      app_version: '2.1.0',
      sqlcipher_enabled: true
    )
    expect(created[:record][:payload]['sync_status']).to eq('local_offline_only')
    expect(created[:record][:payload]['degraded_mode']).to be(true)

    reconciled = service.reconcile_delta(
      tenant_id: tenant_a,
      id: created[:record][:id],
      client_rev: 0,
      local_changes: [{ op: 'upsert', table: 'notes', row_id: 'n-1' }]
    )
    expect(reconciled[:sync_status]).to eq('local_offline_only')
    expect(reconciled[:degraded_mode]).to be(true)
  end

  it 'replays the same record on Idempotency-Key collision' do
    first = service.register_client(
      tenant_id: tenant_a,
      actor_id: 'user-1',
      platform: 'macos',
      app_version: '2.1.0',
      idempotency_key: 'idem-f39-1'
    )
    second = service.register_client(
      tenant_id: tenant_a,
      actor_id: 'user-1',
      platform: 'macos',
      app_version: '2.1.0',
      idempotency_key: 'idem-f39-1'
    )

    expect(second[:record][:id]).to eq(first[:record][:id])
  end

  it 'enforces optimistic locking with ConflictError on stale expected_version' do
    created = service.register_client(
      tenant_id: tenant_a,
      actor_id: 'user-1',
      platform: 'macos',
      app_version: '2.1.0'
    )

    expect do
      service.update_client(
        tenant_id: tenant_a,
        actor_id: 'user-1',
        id: created[:record][:id],
        expected_version: 99,
        app_version: '2.2.0'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)
  end

  it 'isolates clients across tenants with NotFoundError' do
    created = service.register_client(
      tenant_id: tenant_a,
      actor_id: 'user-1',
      platform: 'macos',
      app_version: '2.1.0'
    )

    expect do
      service.get_client(tenant_id: tenant_b, id: created[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
  end

  it 'never refunds the immutable usage ledger when deleting a client' do
    created = service.register_client(
      tenant_id: tenant_a,
      actor_id: 'user-1',
      platform: 'macos',
      app_version: '2.1.0'
    )
    usage_before = service.total_usage(tenant_id: tenant_a)
    expect(usage_before).to eq(1)

    deleted = service.delete_client(tenant_id: tenant_a, id: created[:record][:id])
    expect(deleted[:deleted]).to be(true)
    expect(service.total_usage(tenant_id: tenant_a)).to eq(usage_before)
  end
end
