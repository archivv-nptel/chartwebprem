# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/batch4/f17_storage_partitions'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'

RSpec.describe Chartwebprem::Batch4::F17StoragePartitions do
  let(:tmpdir) { Dir.mktmpdir('chartwebprem_f17_spec') }
  let(:sqlite_path) { File.join(tmpdir, 'f17.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: sqlite_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) do
    described_class.new(
      repo: repo,
      degraded_registry: degraded_registry
    )
  end

  after do
    FileUtils.rm_rf(tmpdir)
  end

  it 'computes deterministic SHA-256 tenant shard assignments' do
    first = service.compute_shard(tenant_id: 'tenant-alpha', shard_count: 16)
    second = service.compute_shard(tenant_id: 'tenant-alpha', shard_count: 16)

    expect(first).to eq(second)
    expect(first[:shard_index]).to be_between(0, 15)
    expect(first[:digest_sha256]).to match(/\A[0-9a-f]{64}\z/)
  end

  it 'creates idempotent monthly Postgres partition DDL with CloudEvent 1.0' do
    result = service.create_partition_plan(
      tenant_id: 'tenant-a',
      actor_id: 'actor-1',
      table_name: 'telemetry_events',
      start_date: '2026-01-15',
      periods: 3,
      granularity: 'monthly',
      shard_count: 8,
      retention_days: 30
    )

    expect(result[:feature_id]).to eq('R21-F17')
    expect(result[:entity_key]).to eq('chartwebprem_storage_partition_catalog_f17')
    expect(result[:degraded_mode]).to be(false)
    expect(result[:routing_mode]).to eq('read_write')

    partitions = result[:record][:payload]['partitions']
    expect(partitions.length).to eq(3)
    expect(partitions[0]['ddl']).to eq(
      'CREATE TABLE IF NOT EXISTS telemetry_events_y2026m01 PARTITION OF telemetry_events ' \
      "FOR VALUES FROM ('2026-01-01') TO ('2026-02-01');"
    )
    expect(partitions[2]['name']).to eq('telemetry_events_y2026m03')

    event = result[:event]
    expect(event['specversion']).to eq('1.0')
    expect(event['type']).to eq('com.meridian.r21.postgres_object_store_partitioning_backup.v1')
    expect(event['tenantid']).to eq('tenant-a')
  end

  it 'creates idempotent daily Postgres partition DDL' do
    result = service.create_partition_plan(
      tenant_id: 'tenant-a',
      actor_id: 'actor-1',
      table_name: 'audit_logs',
      start_date: '2026-05-01',
      periods: 2,
      granularity: 'daily',
      shard_count: 4,
      retention_days: 14
    )

    partitions = result[:record][:payload]['partitions']
    expect(partitions[0]['name']).to eq('audit_logs_20260501')
    expect(partitions[1]['name']).to eq('audit_logs_20260502')
  end

  it 'rejects SQL-injection table names with ArgumentError' do
    expect do
      service.create_partition_plan(
        tenant_id: 'tenant-a',
        actor_id: 'actor-1',
        table_name: 'events; DROP TABLE users;--',
        start_date: '2026-01-01'
      )
    end.to raise_error(ArgumentError, /Invalid SQL identifier/)
  end

  it 'records SHA-256 verified backup manifests and enforces minimum retention policy' do
    plan = service.create_partition_plan(
      tenant_id: 'tenant-a',
      actor_id: 'actor-1',
      table_name: 'billing_ledger',
      start_date: '2026-03-01',
      retention_days: 30
    )[:record]

    digest = Chartwebprem::RuntimePrimitives.sha256_hex('snapshot-bytes-v1')
    manifest = service.record_backup_manifest(
      tenant_id: 'tenant-a',
      actor_id: 'actor-1',
      plan_id: plan[:id],
      snapshot_uri: 's3://chartwebprem-backups/billing/2026-03.tar.zst',
      payload_digest: digest,
      retention_days: 7,
      size_bytes: 2048
    )

    payload = manifest[:record][:payload]
    expect(payload['record_type']).to eq('backup_manifest')
    expect(payload['payload_sha256']).to eq(digest)
    expect(payload['verified']).to be(true)
    expect(payload['manifest_sha256']).to match(/\A[0-9a-f]{64}\z/)

    expect do
      service.record_backup_manifest(
        tenant_id: 'tenant-a',
        actor_id: 'actor-1',
        plan_id: plan[:id],
        snapshot_uri: 's3://chartwebprem-backups/billing/2026-04.tar.zst',
        payload_digest: digest,
        retention_days: 6
      )
    end.to raise_error(ArgumentError, /retention_days must be at least 7/)

    expect do
      service.record_backup_manifest(
        tenant_id: 'tenant-a',
        actor_id: 'actor-1',
        plan_id: plan[:id],
        snapshot_uri: 's3://chartwebprem-backups/billing/2026-04.tar.zst',
        payload_digest: 'not-a-sha256',
        retention_days: 30
      )
    end.to raise_error(ArgumentError, /SHA-256/)
  end

  it 'routes degraded tenants to read-only fallback without affecting healthy tenants' do
    created = service.create_partition_plan(
      tenant_id: 'tenant-degraded',
      actor_id: 'actor-1',
      table_name: 'metrics',
      start_date: '2026-02-01'
    )[:record]

    degraded_registry.set('tenant-degraded', true)

    fallback = service.create_partition_plan(
      tenant_id: 'tenant-degraded',
      actor_id: 'actor-1',
      table_name: 'metrics_v2',
      start_date: '2026-03-01'
    )
    expect(fallback[:degraded_mode]).to be(true)
    expect(fallback[:routing_mode]).to eq('read_only')
    expect(fallback[:write_blocked]).to be(true)
    expect(fallback[:existing_plans].map { |p| p[:id] }).to include(created[:id])

    fetched = service.get_partition_plan(tenant_id: 'tenant-degraded', id: created[:id])
    expect(fetched[:id]).to eq(created[:id])

    healthy = service.create_partition_plan(
      tenant_id: 'tenant-healthy',
      actor_id: 'actor-2',
      table_name: 'metrics',
      start_date: '2026-02-01'
    )
    expect(healthy[:degraded_mode]).to be(false)
    expect(healthy[:routing_mode]).to eq('read_write')
  end

  it 'replays Idempotency-Key without creating duplicate records' do
    first = service.create_partition_plan(
      tenant_id: 'tenant-a',
      actor_id: 'actor-1',
      table_name: 'orders',
      start_date: '2026-01-01',
      idempotency_key: 'idem-f17-001'
    )
    second = service.create_partition_plan(
      tenant_id: 'tenant-a',
      actor_id: 'actor-1',
      table_name: 'orders',
      start_date: '2026-01-01',
      idempotency_key: 'idem-f17-001'
    )

    expect(second[:record][:id]).to eq(first[:record][:id])
    expect(service.list_partition_plans(tenant_id: 'tenant-a').length).to eq(1)
  end

  it 'enforces optimistic locking with ConflictError on stale expected_version' do
    created = service.create_partition_plan(
      tenant_id: 'tenant-a',
      actor_id: 'actor-1',
      table_name: 'invoices',
      start_date: '2026-01-01',
      periods: 2
    )[:record]

    updated = service.update_partition_plan(
      tenant_id: 'tenant-a',
      actor_id: 'actor-1',
      id: created[:id],
      expected_version: 1,
      periods: 4,
      retention_days: 60
    )[:record]
    expect(updated[:version]).to eq(2)
    expect(updated[:payload]['periods']).to eq(4)

    expect do
      service.update_partition_plan(
        tenant_id: 'tenant-a',
        actor_id: 'actor-1',
        id: created[:id],
        expected_version: 1,
        periods: 6
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)
  end

  it 'enforces strict cross-tenant isolation with NotFoundError' do
    created = service.create_partition_plan(
      tenant_id: 'tenant-owner',
      actor_id: 'actor-1',
      table_name: 'secrets_meta',
      start_date: '2026-01-01'
    )[:record]

    expect do
      service.get_partition_plan(tenant_id: 'tenant-other', id: created[:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.update_partition_plan(
        tenant_id: 'tenant-other',
        actor_id: 'actor-2',
        id: created[:id],
        expected_version: 1,
        periods: 5
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.delete_partition_plan(tenant_id: 'tenant-other', id: created[:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.record_backup_manifest(
        tenant_id: 'tenant-other',
        actor_id: 'actor-2',
        plan_id: created[:id],
        snapshot_uri: 's3://bucket/x.tar.zst',
        payload_digest: Chartwebprem::RuntimePrimitives.sha256_hex('x'),
        retention_days: 30
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
  end

  it 'never refunds immutable usage ledger entries on delete' do
    created = service.create_partition_plan(
      tenant_id: 'tenant-a',
      actor_id: 'actor-1',
      table_name: 'events_archive',
      start_date: '2026-01-01'
    )[:record]

    usage_before = service.total_usage(tenant_id: 'tenant-a')
    expect(usage_before).to eq(1)

    deleted = service.delete_partition_plan(tenant_id: 'tenant-a', id: created[:id])
    expect(deleted[:deleted]).to be(true)
    expect(service.total_usage(tenant_id: 'tenant-a')).to eq(usage_before)
  end
end
