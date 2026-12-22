# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch7/f34_offline_pwa'

RSpec.describe Chartwebprem::Batch7::F34OfflinePwa do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f34_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) do
    described_class.new(
      repo: repo,
      degraded_registry: degraded_registry
    )
  end

  after { FileUtils.rm_rf(tmpdir) }

  it 'deduplicates offline mutations by client_op_id and advances cursor_seq monotonically' do
    res = service.reconcile_mutations(
      existing_ops: [{ 'client_op_id' => 'op-1', 'cursor_seq' => 1, 'kind' => 'ack' }],
      incoming_ops: [
        { 'client_op_id' => 'op-1', 'kind' => 'ack' },
        { 'client_op_id' => 'op-2', 'kind' => 'reply' },
        { 'client_op_id' => 'op-2', 'kind' => 'reply' },
        { 'client_op_id' => 'op-3', 'kind' => 'resolve' }
      ]
    )

    expect(res[:applied_count]).to eq(2)
    expect(res[:deduplicated_count]).to eq(2)
    expect(res[:cursor_seq]).to eq(3)
    expect(res[:ops].map { |op| op['client_op_id'] }).to eq(%w[op-1 op-2 op-3])
    expect(res[:ops].map { |op| op['cursor_seq'] }).to eq([1, 2, 3])
  end

  it 'tracks Lighthouse PWA SLA and marks degraded tenants as read_only_cache' do
    passing = service.create_cursor(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      device_id: 'ios-17',
      lighthouse_pwa_score: 95,
      pending_ops: [{ 'client_op_id' => 'op-a', 'kind' => 'read' }]
    )
    expect(passing[:record][:payload]['sla_met']).to be(true)
    expect(passing[:record][:payload]['sync_mode']).to eq('bidirectional')
    expect(passing[:record][:payload]['degraded_mode']).to be(false)
    expect(passing[:event]['specversion']).to eq('1.0')
    expect(passing[:event]['type']).to eq(described_class::EVENT_TYPE)

    failing = service.create_cursor(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      device_id: 'android-14',
      lighthouse_pwa_score: 94
    )
    expect(failing[:record][:payload]['sla_met']).to be(false)

    degraded_registry.set('acct-deg', true)
    deg = service.create_cursor(
      tenant_id: 'acct-deg',
      actor_id: 'user-1',
      device_id: 'ios-deg',
      lighthouse_pwa_score: 98
    )
    expect(deg[:record][:payload]['sync_mode']).to eq('read_only_cache')
    expect(deg[:record][:payload]['degraded_mode']).to be(true)
  end

  it 'enforces score bounds, idempotency, optimistic locking, cross-tenant isolation, and immutable usage' do
    expect do
      service.create_cursor(
        tenant_id: 'acct-1',
        actor_id: 'user-1',
        device_id: 'ios-bad',
        lighthouse_pwa_score: 101
      )
    end.to raise_error(ArgumentError, /out of range/)

    first = service.create_cursor(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      device_id: 'ios-1',
      lighthouse_pwa_score: 97,
      pending_ops: [{ 'client_op_id' => 'op-1', 'kind' => 'sync' }],
      idempotency_key: 'idem-f34-1'
    )
    replay = service.create_cursor(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      device_id: 'ios-1',
      lighthouse_pwa_score: 97,
      pending_ops: [{ 'client_op_id' => 'op-1', 'kind' => 'sync' }],
      idempotency_key: 'idem-f34-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_cursor(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    updated = service.update_cursor(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      id: first[:record][:id],
      expected_version: 1,
      incoming_ops: [
        { 'client_op_id' => 'op-1', 'kind' => 'sync' },
        { 'client_op_id' => 'op-2', 'kind' => 'push_ack' }
      ]
    )
    expect(updated[:record][:version]).to eq(2)
    expect(updated[:record][:payload]['cursor_seq']).to eq(2)
    expect(updated[:record][:payload]['applied_count']).to eq(1)
    expect(updated[:record][:payload]['deduplicated_count']).to eq(1)

    expect do
      service.update_cursor(
        tenant_id: 'acct-1',
        actor_id: 'user-1',
        id: first[:record][:id],
        expected_version: 1,
        incoming_ops: [{ 'client_op_id' => 'op-3', 'kind' => 'stale' }]
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_cursor(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
