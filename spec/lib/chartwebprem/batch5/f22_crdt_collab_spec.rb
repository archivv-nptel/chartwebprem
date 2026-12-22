# frozen_string_literal: true

require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch5/f22_crdt_collab'

RSpec.describe Chartwebprem::Batch5::F22CrdtCollab do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f22_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'merges LWW-Element-Map CRDT deltas commutatively, associatively, and idempotently with deterministic SHA-256 digest' do
    op_a = { key: 'title', value: 'Alpha', lamport_ts: 2, editor_id: 'editor-a' }
    op_b = { key: 'title', value: 'Beta', lamport_ts: 2, editor_id: 'editor-b' }
    op_c = { key: 'body', value: 'Hello', lamport_ts: 1, editor_id: 'editor-c' }

    snap_ab = service.create_snapshot(tenant_id: 'acct-1', actor_id: 'user-1', document_id: 'doc-1')
    after_a = service.apply_delta(
      tenant_id: 'acct-1', actor_id: 'user-1', id: snap_ab[:record][:id], expected_version: 1,
      ops: [op_a, op_c], active_editors: %w[editor-a editor-c]
    )
    after_ab = service.apply_delta(
      tenant_id: 'acct-1', actor_id: 'user-2', id: snap_ab[:record][:id], expected_version: 2,
      ops: [op_b], active_editors: %w[editor-a editor-b editor-c]
    )

    snap_ba = service.create_snapshot(tenant_id: 'acct-1', actor_id: 'user-1', document_id: 'doc-2')
    after_b = service.apply_delta(
      tenant_id: 'acct-1', actor_id: 'user-2', id: snap_ba[:record][:id], expected_version: 1,
      ops: [op_b], active_editors: %w[editor-b]
    )
    after_ba = service.apply_delta(
      tenant_id: 'acct-1', actor_id: 'user-1', id: snap_ba[:record][:id], expected_version: 2,
      ops: [op_a, op_c], active_editors: %w[editor-c editor-b editor-a]
    )

    expect(after_ab[:record][:payload]['crdt_state']).to eq(after_ba[:record][:payload]['crdt_state'])
    expect(after_ab[:record][:payload]['state_sha256']).to eq(after_ba[:record][:payload]['state_sha256'])
    expect(after_ab[:record][:payload]['crdt_state']['title']['value']).to eq('Beta')
    expect(after_ab[:record][:payload]['active_editors']).to eq(%w[editor-a editor-b editor-c])
    expect(after_ab[:record][:payload]['state_sha256']).to match(/\A[0-9a-f]{64}\z/)
    expect(after_a[:record][:version]).to eq(2)
    expect(after_b[:record][:version]).to eq(2)
    expect(after_ab[:event]['specversion']).to eq('1.0')
    expect(after_ab[:event]['type']).to eq(described_class::EVENT_TYPE)

    idempotent = service.apply_delta(
      tenant_id: 'acct-1', actor_id: 'user-1', id: snap_ab[:record][:id], expected_version: 3,
      ops: [op_a, op_b, op_c]
    )
    expect(idempotent[:record][:payload]['state_sha256']).to eq(after_ab[:record][:payload]['state_sha256'])
  end

  it 'blocks apply_delta in degraded mode while allowing read-only snapshot access' do
    created = service.create_snapshot(
      tenant_id: 'acct-1', actor_id: 'user-1', document_id: 'doc-deg',
      initial_ops: [{ key: 'summary', value: 'v1', lamport_ts: 1, editor_id: 'editor-1' }],
      active_editors: %w[editor-1]
    )

    degraded_registry.set('acct-1', true)

    expect do
      service.apply_delta(
        tenant_id: 'acct-1', actor_id: 'user-1', id: created[:record][:id], expected_version: 1,
        ops: [{ key: 'summary', value: 'v2', lamport_ts: 2, editor_id: 'editor-1' }]
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::CircuitOpenError)

    read_only = service.get_snapshot(tenant_id: 'acct-1', id: created[:record][:id])
    expect(read_only[:payload]['crdt_state']['summary']['value']).to eq('v1')
  end

  it 'enforces Idempotency-Key replay, optimistic locking, cross-tenant isolation, and immutable usage ledger on delete' do
    first = service.create_snapshot(
      tenant_id: 'acct-1', actor_id: 'user-1', document_id: 'doc-idem', idempotency_key: 'idem-f22-1'
    )
    replay = service.create_snapshot(
      tenant_id: 'acct-1', actor_id: 'user-1', document_id: 'doc-idem', idempotency_key: 'idem-f22-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_snapshot(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    updated = service.update_snapshot(
      tenant_id: 'acct-1', actor_id: 'user-1', id: first[:record][:id], expected_version: 1,
      active_editors: %w[editor-z editor-a]
    )
    expect(updated[:record][:version]).to eq(2)
    expect(updated[:record][:payload]['active_editors']).to eq(%w[editor-a editor-z])

    expect do
      service.update_snapshot(
        tenant_id: 'acct-1', actor_id: 'user-1', id: first[:record][:id], expected_version: 1,
        active_editors: %w[editor-stale]
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    expect(usage_before).to be > 0
    service.delete_snapshot(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
