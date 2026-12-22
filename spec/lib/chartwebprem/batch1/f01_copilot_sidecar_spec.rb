# frozen_string_literal: true

require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch1/f01_copilot_sidecar'

RSpec.describe Chartwebprem::Batch1::F01CopilotSidecar do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f01_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:service) { described_class.new(repo: repo) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'compiles a valid DAG workflow, persists to SQLite, emits CloudEvent 1.0, and streams SSE checkpoints' do
    result = service.create_workflow(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      name: 'Refund Triage Co-Pilot',
      nodes: %w[ingest classify draft approve],
      edges: [%w[ingest classify], %w[classify draft], %w[draft approve]],
      idempotency_key: 'idem-f01-001'
    )

    expect(result[:feature_id]).to eq('R21-F01')
    expect(result[:record][:payload]['execution_order']).to eq(%w[ingest classify draft approve])
    expect(result[:event]['specversion']).to eq('1.0')
    expect(result[:event]['type']).to eq(described_class::EVENT_TYPE)
    expect(result[:latency_ms]).to be >= 0.0

    sse = service.checkpoint_stream(tenant_id: 'acct-1', id: result[:record][:id])
    expect(sse).to include('event: copilot.checkpoint')
    expect(sse).to include('"node_id":"approve"')
  end

  it 'replays identical record on duplicate Idempotency-Key without creating a second row' do
    first = service.create_workflow(
      tenant_id: 'acct-1', actor_id: 'user-1', name: 'Flow A',
      nodes: %w[a b], edges: [%w[a b]], idempotency_key: 'idem-dup-1'
    )
    second = service.create_workflow(
      tenant_id: 'acct-1', actor_id: 'user-1', name: 'Flow A',
      nodes: %w[a b], edges: [%w[a b]], idempotency_key: 'idem-dup-1'
    )

    expect(second[:record][:id]).to eq(first[:record][:id])
    expect(service.list_workflows(tenant_id: 'acct-1').length).to eq(1)
  end

  it 'rejects cyclic DAGs with ArgumentError (400)' do
    expect do
      service.create_workflow(
        tenant_id: 'acct-1', actor_id: 'user-1', name: 'Cyclic Flow',
        nodes: %w[a b c], edges: [%w[a b], %w[b c], %w[c a]]
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ValidationError, /cycle/i)
  end

  it 'enforces optimistic locking (409) and cross-tenant isolation (404)' do
    created = service.create_workflow(
      tenant_id: 'acct-1', actor_id: 'user-1', name: 'V1 Flow',
      nodes: %w[start end], edges: [%w[start end]]
    )
    id = created[:record][:id]

    expect do
      service.get_workflow(tenant_id: 'acct-2', id: id)
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    updated = service.update_workflow(
      tenant_id: 'acct-1', actor_id: 'user-1', id: id, expected_version: 1,
      name: 'V2 Flow', nodes: %w[start mid end], edges: [%w[start mid], %w[mid end]]
    )
    expect(updated[:record][:version]).to eq(2)

    expect do
      service.update_workflow(
        tenant_id: 'acct-1', actor_id: 'user-1', id: id, expected_version: 1,
        name: 'Stale Flow', nodes: %w[start end], edges: [%w[start end]]
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)
  end

  it 'deletes workflow without refunding the immutable usage ledger' do
    created = service.create_workflow(
      tenant_id: 'acct-1', actor_id: 'user-1', name: 'Temp Flow',
      nodes: %w[a b], edges: [%w[a b]]
    )
    usage_before = service.total_usage(tenant_id: 'acct-1')
    expect(usage_before).to eq(1)

    service.delete_workflow(tenant_id: 'acct-1', id: created[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(1)
    expect do
      service.get_workflow(tenant_id: 'acct-1', id: created[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
  end
end
