# frozen_string_literal: true

require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch7/f31_sovereign_bundle'

RSpec.describe Chartwebprem::Batch7::F31SovereignBundle do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f31_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }
  let(:pinned_api) { "registry.internal/chartwebprem-api@sha256:#{'a' * 64}" }
  let(:pinned_web) { "registry.internal/chartwebprem-web@sha256:#{'b' * 64}" }

  after { FileUtils.rm_rf(tmpdir) }

  it 'validates pinned sha256 images, computes canonical bundle checksums, and checks < 90s cold-boot SLA' do
    res = service.create_release(
      tenant_id: 'acct-1',
      actor_id: 'admin-1',
      release_version: 'v2.4.0-airgap',
      images: [pinned_web, pinned_api],
      boot_time_sec: 42,
      idempotency_key: 'idem-f31-1'
    )

    p = res[:record][:payload]
    expect(p['images']).to eq([pinned_api, pinned_web])
    expect(p['sla_met']).to be(true)
    expect(p['bundle_sha256']).to match(/\A[0-9a-f]{64}\z/)
    expect(res[:event]['specversion']).to eq('1.0')
  end

  it 'rejects unpinned images, freezes rollouts in degraded mode, and enforces idempotency, locking, isolation, and immutable usage' do
    expect do
      service.create_release(
        tenant_id: 'acct-1', actor_id: 'admin-1', release_version: 'v2.4.0',
        images: ['registry.internal/chartwebprem-api:latest']
      )
    end.to raise_error(ArgumentError, /Unpinned image rejected/)

    degraded_registry.set('acct-deg', true)
    expect do
      service.create_release(
        tenant_id: 'acct-deg', actor_id: 'admin-1', release_version: 'v2.4.0',
        images: [pinned_api]
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::CircuitOpenError)

    first = service.create_release(
      tenant_id: 'acct-1', actor_id: 'admin-1', release_version: 'v2.4.1',
      images: [pinned_api], idempotency_key: 'idem-1'
    )
    replay = service.create_release(
      tenant_id: 'acct-1', actor_id: 'admin-1', release_version: 'v2.4.1',
      images: [pinned_api], idempotency_key: 'idem-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_release(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    updated = service.update_release(
      tenant_id: 'acct-1', actor_id: 'admin-1', id: first[:record][:id], expected_version: 1, boot_time_sec: 95
    )
    expect(updated[:record][:version]).to eq(2)
    expect(updated[:record][:payload]['sla_met']).to be(false)

    expect do
      service.update_release(
        tenant_id: 'acct-1', actor_id: 'admin-1', id: first[:record][:id], expected_version: 1, boot_time_sec: 30
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_release(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
