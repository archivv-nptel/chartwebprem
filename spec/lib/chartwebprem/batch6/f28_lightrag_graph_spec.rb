require 'rails_helper'

RSpec.describe Chartwebprem::Batch6::F28LightragGraph do
  let(:account) { create(:account) }
  let(:user) { create(:user, account: account, role: :administrator) }
  let(:repo) do
    Chartwebprem::Persistence::DomainRepository.new(account: account, user: user, feature: described_class::FEATURE_ID,
                                                    signing_secret: SecureRandom.hex(32))
  end
  let(:offline) { Set.new }
  let(:degraded_registry) { ->(tenant) { offline.include?(tenant) } }
  let(:edge_policy) { ->(actor_id:, **_context) { actor_id == user.id } }
  let(:service) { described_class.new(repo: repo, edge_policy: edge_policy, degraded_registry: degraded_registry) }

  let(:sample_entities) { %w[Order Invoice Payment Refund] }
  let(:sample_edges) do
    [
      { from: 'Order', to: 'Invoice', relation: 'generates' },
      { from: 'Invoice', to: 'Payment', relation: 'settled_by' },
      { from: 'Payment', to: 'Refund', relation: 'reversed_by' }
    ]
  end

  it 'runs deterministic 2-hop BFS traversal with hop distances, decay scores, and CloudEvents 1.0' do
    res = service.create_graph(
      tenant_id: account.id,
      actor_id: user.id,
      graph_name: 'billing-graph',
      entities: sample_entities,
      edges: sample_edges,
      idempotency_key: 'idem-f28-1'
    )

    expect(res).to include(feature_id: 'R21-F28', contract_version: 'contracts.rag.graph.http.v1')
    expect(res[:event]).to include('specversion' => '1.0', 'type' => described_class::EVENT_TYPE)

    traversal = service.query_hops(
      actor_id: user.id,
      tenant_id: account.id,
      id: res[:record][:id],
      seed_entity: 'Order',
      max_hops: 2
    )

    expect(traversal[:degraded_mode]).to be(false)
    expect(traversal[:effective_max_hops]).to eq(2)
    expect(traversal[:reachable_count]).to eq(2)
    expect(traversal[:citations]).to eq(sample_edges.first(2).map { |edge| edge.transform_keys(&:to_s) })
    expect(traversal[:nodes]).to eq(
      [
        { 'entity' => 'Invoice', 'hop' => 1, 'score' => 1.0 },
        { 'entity' => 'Payment', 'hop' => 2, 'score' => 0.5 }
      ]
    )
  end

  it 'never traverses a hidden intermediate node or returns its citations' do
    graph = service.create_graph(tenant_id: account.id, actor_id: user.id, graph_name: 'billing', entities: sample_entities, edges: sample_edges)
    args = { tenant_id: account.id, actor_id: user.id, id: graph[:record][:id], seed_entity: 'Order' }
    expect { service.query_hops(**args, actor_id: user.id + 1) }.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
    checked = []
    policy = lambda do |edge:, **context|
      checked << [context[:actor_id], edge['to']]
      edge['to'] != 'Invoice'
    end
    restricted = described_class.new(repo: repo, edge_policy: policy)
    expect(restricted.query_hops(**args)).to include(nodes: [], citations: [], reachable_count: 0)
    expect(checked).to eq([[user.id, 'Invoice']])
    expect(described_class.new(repo: repo).query_hops(**args)[:nodes]).to be_empty
  end

  it 'caps traversal to 1 hop when tenant is in degraded mode' do
    offline.add(account.id)
    res = service.create_graph(
      tenant_id: account.id,
      actor_id: user.id,
      graph_name: 'deg-graph',
      entities: sample_entities,
      edges: sample_edges
    )

    traversal = service.query_hops(
      actor_id: user.id,
      tenant_id: account.id,
      id: res[:record][:id],
      seed_entity: 'Order',
      max_hops: 3
    )

    expect(traversal[:degraded_mode]).to be(true)
    expect(traversal[:effective_max_hops]).to eq(1)
    expect(traversal[:nodes]).to eq([{ 'entity' => 'Invoice', 'hop' => 1, 'score' => 1.0 }])
  end

  it 'rejects empty entities and edges' do
    expect do
      service.create_graph(tenant_id: account.id, actor_id: user.id, graph_name: 'bad', entities: [], edges: sample_edges)
    end.to raise_error(ArgumentError, /entities must be non-empty/)

    expect do
      service.create_graph(tenant_id: account.id, actor_id: user.id, graph_name: 'bad', entities: sample_entities, edges: [])
    end.to raise_error(ArgumentError, /edges must be non-empty/)
  end

  it 'enforces max_hops bounds, idempotency, locking, tenant isolation, and immutable usage' do
    first = service.create_graph(
      tenant_id: account.id,
      actor_id: user.id,
      graph_name: 'g1',
      entities: sample_entities,
      edges: sample_edges,
      idempotency_key: 'idem-replay'
    )
    replay = service.create_graph(
      tenant_id: account.id,
      actor_id: user.id,
      graph_name: 'g1',
      entities: sample_entities,
      edges: sample_edges,
      idempotency_key: 'idem-replay'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.query_hops(actor_id: user.id, tenant_id: account.id, id: first[:record][:id], seed_entity: 'Order', max_hops: 4)
    end.to raise_error(ArgumentError, /between 1 and 3/)

    expect do
      service.get_graph(tenant_id: account.id + 1, id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    updated = service.update_graph(
      tenant_id: account.id,
      actor_id: user.id,
      id: first[:record][:id],
      expected_version: 1,
      entities: sample_entities,
      edges: sample_edges.first(2)
    )
    expect(updated[:record][:version]).to eq(2)

    expect do
      service.update_graph(
        tenant_id: account.id,
        actor_id: user.id,
        id: first[:record][:id],
        expected_version: 1,
        entities: sample_entities,
        edges: sample_edges.first(2)
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: account.id)
    service.delete_graph(tenant_id: account.id, id: first[:record][:id])
    expect(service.total_usage(tenant_id: account.id)).to eq(usage_before)
  end
end
