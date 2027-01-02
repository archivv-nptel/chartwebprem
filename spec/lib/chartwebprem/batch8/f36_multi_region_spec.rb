# frozen_string_literal: true

require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch8/f36_multi_region'

RSpec.describe Chartwebprem::Batch8::F36MultiRegion do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f36_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'provisions active-active geo-replicated shards and enforces < 80ms TTFB SLA' do
    res = service.create_shard(
      tenant_id: 'acct-1',
      actor_id: 'admin-1',
      home_region: 'eu-central-1',
      replica_regions: %w[us-east-1 ap-south-1],
      residency_locked: false,
      edge_ttfb_ms: 44,
      idempotency_key: 'idem-f36-1'
    )

    p = res[:record][:payload]
    expect(p['home_region']).to eq('eu-central-1')
    expect(p['replica_regions']).to eq(%w[us-east-1 ap-south-1])
    expect(p['sla_met']).to be(true)
    expect(p['routing_mode']).to eq('active_active')
    expect(res[:event]['specversion']).to eq('1.0')
  end

  it 'enforces residency lock, degraded home_region_read_only, idempotency, locking, isolation, and immutable usage' do
    expect do
      service.create_shard(
        tenant_id: 'acct-1', actor_id: 'admin-1', home_region: 'eu-central-1',
        replica_regions: %w[us-east-1], residency_locked: true
      )
    end.to raise_error(ArgumentError, /Cross-region replicas forbidden/)

    degraded_registry.set('acct-deg', true)
    deg = service.create_shard(
      tenant_id: 'acct-deg', actor_id: 'admin-1', home_region: 'us-east-1',
      replica_regions: %w[eu-central-1], residency_locked: false
    )
    expect(deg[:record][:payload]['routing_mode']).to eq('home_region_read_only')
    expect(deg[:record][:payload]['replica_regions']).to eq([])

    first = service.create_shard(
      tenant_id: 'acct-1', actor_id: 'admin-1', home_region: 'ap-south-1',
      residency_locked: true, idempotency_key: 'idem-1'
    )
    replay = service.create_shard(
      tenant_id: 'acct-1', actor_id: 'admin-1', home_region: 'ap-south-1',
      residency_locked: true, idempotency_key: 'idem-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_shard(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    updated = service.update_shard(
      tenant_id: 'acct-1', actor_id: 'admin-1', id: first[:record][:id], expected_version: 1, edge_ttfb_ms: 95
    )
    expect(updated[:record][:version]).to eq(2)
    expect(updated[:record][:payload]['sla_met']).to be(false)

    expect do
      service.update_shard(
        tenant_id: 'acct-1', actor_id: 'admin-1', id: first[:record][:id], expected_version: 1, edge_ttfb_ms: 20
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_shard(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
