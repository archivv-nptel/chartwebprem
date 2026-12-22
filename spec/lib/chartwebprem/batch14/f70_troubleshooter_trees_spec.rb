# frozen_string_literal: true

require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch14/f70_troubleshooter_trees'

RSpec.describe Chartwebprem::Batch14::F70TroubleshooterTrees do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f70_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'validates DAG via Kahn topological sort, enforces zero PII before submit, and rejects cycles' do
    ok = service.create_tree(
      tenant_id: 'acct-1', actor_id: 'agent-1', tree_name: 'billing-triage',
      nodes: %w[start check_invoice refund_handoff],
      edges: [%w[start check_invoice], %w[check_invoice refund_handoff]],
      idempotency_key: 'idem-f70-1'
    )
    expect(ok[:record][:payload]['topological_order']).to eq(%w[start check_invoice refund_handoff])
    expect(ok[:record][:payload]['pii_collected_before_submit']).to be(false)
    expect(ok[:record][:payload]['dead_end_handoff_enabled']).to be(true)

    expect do
      service.create_tree(
        tenant_id: 'acct-1', actor_id: 'agent-1', tree_name: 'cyclic-tree',
        nodes: %w[a b], edges: [%w[a b], %w[b a]]
      )
    end.to raise_error(ArgumentError, /cycle/i)
  end

  it 'enforces degraded linear fallback, idempotency, locking, isolation, and immutable usage' do
    degraded_registry.set('acct-deg', true)
    deg = service.create_tree(
      tenant_id: 'acct-deg', actor_id: 'agent-1', tree_name: 'faq-tree',
      nodes: %w[start end], edges: [%w[start end]]
    )
    expect(deg[:record][:payload]['execution_mode']).to eq('linear_faq_fallback')

    first = service.create_tree(
      tenant_id: 'acct-1', actor_id: 'agent-1', tree_name: 'login-tree',
      nodes: %w[start reset], edges: [%w[start reset]], idempotency_key: 'idem-1'
    )
    replay = service.create_tree(
      tenant_id: 'acct-1', actor_id: 'agent-1', tree_name: 'login-tree',
      nodes: %w[start reset], edges: [%w[start reset]], idempotency_key: 'idem-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_tree(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.update_tree(
        tenant_id: 'acct-1', actor_id: 'agent-1', id: first[:record][:id], expected_version: 9, dead_end_handoff_enabled: false
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_tree(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
