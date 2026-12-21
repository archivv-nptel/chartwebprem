# frozen_string_literal: true

require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch5/f21_edge_perf'

RSpec.describe Chartwebprem::Batch5::F21EdgePerf do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f21_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'computes P95 latency reduction >= 40% SLA, deterministic singleflight SHA-256 key, and CloudEvent 1.0' do
    res = service.create_benchmark(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      route_key: '/api/v1/accounts/conversations',
      baseline_samples_ms: [180, 200, 220, 250, 300],
      optimized_samples_ms: [45, 55, 60, 75, 90],
      cache_hit_rate: 0.92,
      idempotency_key: 'idem-f21-1'
    )

    p = res[:record][:payload]
    expect(p['sla_met']).to be(true)
    expect(p['reduction_pct']).to be >= 40.0
    expect(p['singleflight_key_sha256']).to match(/\A[0-9a-f]{64}\z/)
    expect(res[:event]['specversion']).to eq('1.0')
  end

  it 'bypasses cache in degraded mode and enforces validation, idempotency, locking, tenant isolation, and immutable usage' do
    degraded_registry.set('acct-deg', true)
    deg = service.create_benchmark(
      tenant_id: 'acct-deg',
      actor_id: 'user-1',
      route_key: '/api/v1/accounts/conversations',
      baseline_samples_ms: [200, 250],
      optimized_samples_ms: [50, 60]
    )
    expect(deg[:record][:payload]['degraded_mode']).to be(true)
    expect(deg[:record][:payload]['recommended_ttl_seconds']).to eq(0)

    expect do
      service.create_benchmark(
        tenant_id: 'acct-1', actor_id: 'user-1', route_key: '/r', baseline_samples_ms: [], optimized_samples_ms: [10]
      )
    end.to raise_error(ArgumentError, /non-empty/)

    first = service.create_benchmark(
      tenant_id: 'acct-1', actor_id: 'user-1', route_key: '/r1',
      baseline_samples_ms: [200], optimized_samples_ms: [80], idempotency_key: 'idem-1'
    )
    replay = service.create_benchmark(
      tenant_id: 'acct-1', actor_id: 'user-1', route_key: '/r1',
      baseline_samples_ms: [200], optimized_samples_ms: [80], idempotency_key: 'idem-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_benchmark(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    updated = service.update_benchmark(
      tenant_id: 'acct-1', actor_id: 'user-1', id: first[:record][:id], expected_version: 1,
      baseline_samples_ms: [200], optimized_samples_ms: [70]
    )
    expect(updated[:record][:version]).to eq(2)

    expect do
      service.update_benchmark(
        tenant_id: 'acct-1', actor_id: 'user-1', id: first[:record][:id], expected_version: 1,
        baseline_samples_ms: [200], optimized_samples_ms: [70]
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_benchmark(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
