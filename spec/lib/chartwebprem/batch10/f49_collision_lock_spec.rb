# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch10/f49_collision_lock'

RSpec.describe Chartwebprem::Batch10::F49CollisionLock do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f49_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'acquires strict collision lock, blocks another active agent, and allows stale-lock takeover after TTL expiry' do
    base_time = 1_700_000_000
    acquired = service.acquire_lock(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      ticket_id: 'tkt-42',
      lock_holder_id: 'agent-1',
      draft_text: 'Initial reply draft',
      heartbeat_ttl_seconds: 15,
      now_epoch: base_time,
      idempotency_key: 'idem-f49-1'
    )
    payload = acquired[:record][:payload]
    expect(payload['lock_mode']).to eq('strict_collision_lock')
    expect(payload['degraded_mode']).to eq(false)
    expect(payload['expires_at_epoch']).to eq(base_time + 15)
    expect(payload['draft_sha256']).to eq(Digest::SHA256.hexdigest('Initial reply draft'))
    expect(acquired[:event]['type']).to eq(described_class::EVENT_TYPE)
    expect(acquired[:event]['specversion']).to eq('1.0')

    expect do
      service.update_lock(
        tenant_id: 'acct-1',
        actor_id: 'agent-2',
        id: acquired[:record][:id],
        expected_version: 1,
        draft_text: 'Hijack attempt',
        now_epoch: base_time + 10
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError, /held by another active agent/)

    taken_over = service.update_lock(
      tenant_id: 'acct-1',
      actor_id: 'agent-2',
      id: acquired[:record][:id],
      expected_version: 1,
      draft_text: 'Takeover draft after expiry',
      now_epoch: base_time + 15
    )
    expect(taken_over[:record][:version]).to eq(2)
    expect(taken_over[:record][:payload]['lock_holder_id']).to eq('agent-2')
    expect(taken_over[:record][:payload]['draft_sha256']).to eq(Digest::SHA256.hexdigest('Takeover draft after expiry'))
  end

  it 'rejects invalid TTL, supports degraded advisory mode, idempotency, locking, isolation, and immutable usage' do
    expect do
      service.acquire_lock(
        tenant_id: 'acct-1',
        actor_id: 'agent-1',
        ticket_id: 'tkt-99',
        heartbeat_ttl_seconds: 3
      )
    end.to raise_error(ArgumentError, /heartbeat_ttl_seconds/)

    expect do
      service.acquire_lock(
        tenant_id: 'acct-1',
        actor_id: 'agent-1',
        ticket_id: 'tkt-99',
        heartbeat_ttl_seconds: 121
      )
    end.to raise_error(ArgumentError, /heartbeat_ttl_seconds/)

    degraded_registry.set('acct-deg', true)
    deg = service.acquire_lock(
      tenant_id: 'acct-deg',
      actor_id: 'agent-1',
      ticket_id: 'tkt-deg',
      draft_text: 'Advisory draft'
    )
    expect(deg[:record][:payload]['lock_mode']).to eq('advisory_lock_only')
    expect(deg[:record][:payload]['degraded_mode']).to eq(true)

    first = service.acquire_lock(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      ticket_id: 'tkt-100',
      draft_text: 'Draft v1',
      now_epoch: 1_700_000_100,
      idempotency_key: 'idem-lock-1'
    )
    replay = service.acquire_lock(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      ticket_id: 'tkt-100',
      draft_text: 'Draft v1',
      now_epoch: 1_700_000_100,
      idempotency_key: 'idem-lock-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_lock(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect(service.list_locks(tenant_id: 'acct-1').map { |r| r[:id] }).to include(first[:record][:id])

    updated = service.update_lock(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      id: first[:record][:id],
      expected_version: 1,
      draft_text: 'Draft v2',
      now_epoch: 1_700_000_105
    )
    expect(updated[:record][:version]).to eq(2)

    expect do
      service.update_lock(
        tenant_id: 'acct-1',
        actor_id: 'agent-1',
        id: first[:record][:id],
        expected_version: 1,
        draft_text: 'Stale version',
        now_epoch: 1_700_000_106
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    released = service.release_lock(tenant_id: 'acct-1', id: first[:record][:id])
    expect(released).to eq({ deleted: true, id: first[:record][:id], feature_id: described_class::FEATURE_ID })
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
