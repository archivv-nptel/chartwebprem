# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch6/f28_lightrag_graph'

RSpec.describe Chartwebprem::Batch6::F28LightragGraph do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f28_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  let(:sample_entities) { %w[Order Invoice Payment Refund] }
  let(:sample_edges) do
    [
      { from: 'Order', to: 'Invoice', relation: 'generates' },
      { from: 'Invoice', to: 'Payment', relation: 'settled_by' },
      { from: 'Payment', to: 'Refund', relation: 'reversed_by' }
    ]
  end

  after { FileUtils.rm_rf(tmpdir) }

  it 'runs deterministic 2-hop BFS traversal with hop distances, decay scores, and CloudEvents 1.0' do
    res = service.create_graph(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      graph_name: 'billing-graph',
      entities: sample_entities,
      edges: sample_edges,
      idempotency_key: 'idem-f28-1'
    )

    expect(res[:feature_id]).to eq('R21-F28')
    expect(res[:contract_version]).to eq('contracts.rag.graph.http.v1')
    expect(res[:event]['specversion']).to eq('1.0')
    expect(res[:event]['type']).to eq(described_class::EVENT_TYPE)

    traversal = service.query_hops(
      tenant_id: 'acct-1',
      id: res[:record][:id],
      seed_entity: 'Order',
      max_hops: 2
    )

    expect(traversal[:degraded_mode]).to be(false)
    expect(traversal[:effective_max_hops]).to eq(2)
    expect(traversal[:reachable_count]).to eq(2)
    expect(traversal[:nodes]).to eq(
      [
        { 'entity' => 'Invoice', 'hop' => 1, 'score' => 1.0 },
        { 'entity' => 'Payment', 'hop' => 2, 'score' => 0.5 }
      ]
    )
  end

  it 'caps traversal to 1 hop when tenant is in degraded mode' do
    degraded_registry.set('acct-deg', true)
    res = service.create_graph(
      tenant_id: 'acct-deg',
      actor_id: 'user-1',
      graph_name: 'deg-graph',
      entities: sample_entities,
      edges: sample_edges
    )

    traversal = service.query_hops(
      tenant_id: 'acct-deg',
      id: res[:record][:id],
      seed_entity: 'Order',
      max_hops: 3
    )

    expect(traversal[:degraded_mode]).to be(true)
    expect(traversal[:effective_max_hops]).to eq(1)
    expect(traversal[:nodes]).to eq([{ 'entity' => 'Invoice', 'hop' => 1, 'score' => 1.0 }])
  end

  it 'enforces max_hops bounds, non-empty validation, idempotency, locking, tenant isolation, and immutable usage' do
    first = service.create_graph(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      graph_name: 'g1',
      entities: sample_entities,
      edges: sample_edges,
      idempotency_key: 'idem-replay'
    )
    replay = service.create_graph(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      graph_name: 'g1',
      entities: sample_entities,
      edges: sample_edges,
      idempotency_key: 'idem-replay'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.query_hops(tenant_id: 'acct-1', id: first[:record][:id], seed_entity: 'Order', max_hops: 4)
    end.to raise_error(ArgumentError, /between 1 and 3/)

    expect do
      service.create_graph(tenant_id: 'acct-1', actor_id: 'user-1', graph_name: 'bad', entities: [], edges: sample_edges)
    end.to raise_error(ArgumentError, /entities must be non-empty/)

    expect do
      service.create_graph(tenant_id: 'acct-1', actor_id: 'user-1', graph_name: 'bad', entities: sample_entities, edges: [])
    end.to raise_error(ArgumentError, /edges must be non-empty/)

    expect do
      service.get_graph(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    updated = service.update_graph(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      id: first[:record][:id],
      expected_version: 1,
      entities: sample_entities,
      edges: sample_edges.first(2)
    )
    expect(updated[:record][:version]).to eq(2)

    expect do
      service.update_graph(
        tenant_id: 'acct-1',
        actor_id: 'user-1',
        id: first[:record][:id],
        expected_version: 1,
        entities: sample_entities,
        edges: sample_edges.first(2)
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_graph(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
