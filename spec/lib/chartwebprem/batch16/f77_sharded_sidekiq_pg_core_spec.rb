# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch16/f77_sharded_sidekiq_pg_core'

RSpec.describe Chartwebprem::Batch16::F77ShardedSidekiqPgCore do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f77_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'computes deterministic org-keyed SHA-256 shard and partition month with zero_downtime_ddl' do
    expected_index = Digest::SHA256.hexdigest('acct-1')[0, 8].to_i(16) % 16

    created = service.create_topology(
      tenant_id: 'acct-1',
      actor_id: 'ops-1',
      partition_month: '2026-12'
    )

    payload = created[:record][:payload]
    expect(created[:feature_id]).to eq('R21-F77')
    expect(created[:entity_key]).to eq('chartwebprem_shard_topologies_f77')
    expect(payload['contract_version']).to eq('internal.core.v1')
    expect(payload['partition_month']).to eq('2026-12')
    expect(payload['shard_count']).to eq(16)
    expect(payload['target_msg_per_min']).to eq(10_000)
    expect(payload['shard_index']).to eq(expected_index)
    expect(payload['queue_name']).to eq("org_shard_#{expected_index}")
    expect(payload['zero_downtime_ddl']).to be(true)
    expect(payload['dispatch_mode']).to eq('org_keyed_sharded_sidekiq')
    expect(payload['degraded_mode']).to be(false)
    expect(created[:event]['specversion']).to eq('1.0')
    expect(created[:event]['type']).to eq(described_class::EVENT_TYPE)
  end

  it 'rejects invalid partition_month, shard_count, and target_msg_per_min' do
    %w[2026-13 2026-00 1999-05 2026-5 bad].each do |invalid_month|
      expect do
        service.create_topology(tenant_id: 'acct-1', actor_id: 'ops-1', partition_month: invalid_month)
      end.to raise_error(ArgumentError, /partition_month/)
    end

    [1, 65, '16', 16.0].each do |invalid_shards|
      expect do
        service.create_topology(
          tenant_id: 'acct-1', actor_id: 'ops-1', partition_month: '2026-12', shard_count: invalid_shards
        )
      end.to raise_error(ArgumentError, /shard_count/)
    end

    [99, 0, -100, '10000'].each do |invalid_rate|
      expect do
        service.create_topology(
          tenant_id: 'acct-1', actor_id: 'ops-1', partition_month: '2026-12', target_msg_per_min: invalid_rate
        )
      end.to raise_error(ArgumentError, /target_msg_per_min/)
    end
  end

  it 'enforces degraded-mode fallback, idempotency, locking, tenant isolation, and immutable usage ledger' do
    degraded_registry.set('acct-deg', true)
    degraded = service.create_topology(
      tenant_id: 'acct-deg', actor_id: 'ops-1', partition_month: '2026-12', shard_count: 8, target_msg_per_min: 5_000
    )
    expect(degraded[:record][:payload]['dispatch_mode']).to eq('default_shared_queue')
    expect(degraded[:record][:payload]['degraded_mode']).to be(true)

    first = service.create_topology(
      tenant_id: 'acct-1', actor_id: 'ops-1', partition_month: '2026-12',
      shard_count: 16, target_msg_per_min: 20_000, idempotency_key: 'idem-f77-1'
    )
    replay = service.create_topology(
      tenant_id: 'acct-1', actor_id: 'ops-1', partition_month: '2026-12',
      shard_count: 16, target_msg_per_min: 20_000, idempotency_key: 'idem-f77-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_topology(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.update_topology(
        tenant_id: 'acct-1', actor_id: 'ops-1', id: first[:record][:id],
        expected_version: 9, shard_count: 32
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    updated = service.update_topology(
      tenant_id: 'acct-1', actor_id: 'ops-1', id: first[:record][:id],
      expected_version: first[:record][:version], partition_month: '2027-01', shard_count: 32
    )
    expected_index = Digest::SHA256.hexdigest('acct-1')[0, 8].to_i(16) % 32
    expect(updated[:record][:payload]['partition_month']).to eq('2027-01')
    expect(updated[:record][:payload]['shard_count']).to eq(32)
    expect(updated[:record][:payload]['shard_index']).to eq(expected_index)
    expect(updated[:record][:payload]['queue_name']).to eq("org_shard_#{expected_index}")
    expect(service.list_topologies(tenant_id: 'acct-1').length).to eq(1)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_topology(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)

    expect do
      service.get_topology(tenant_id: 'acct-1', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
  end
end
