# frozen_string_literal: true

require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch9/f41_mcp_action_engine'

RSpec.describe Chartwebprem::Batch9::F41McpActionEngine do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f41_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'executes deterministic MCP actions within spend cap and gates over-cap refunds to approval_required' do
    ok = service.create_procedure(
      tenant_id: 'acct-1', actor_id: 'agent-1', procedure_name: 'Small Refund',
      tool_name: 'refund_order', amount_cents: 2500, spend_cap_cents: 5000, idempotency_key: 'idem-f41-1'
    )
    expect(ok[:record][:payload]['fsm_state']).to eq('executed')
    expect(ok[:record][:payload]['procedure_sha256']).to match(/\A[0-9a-f]{64}\z/)

    gated = service.create_procedure(
      tenant_id: 'acct-1', actor_id: 'agent-1', procedure_name: 'Large Refund',
      tool_name: 'refund_order', amount_cents: 15_000, spend_cap_cents: 5000
    )
    expect(gated[:record][:payload]['fsm_state']).to eq('approval_required')
  end

  it 'rejects unknown tools, enforces degraded dry_run_only, idempotency, locking, isolation, and immutable usage' do
    expect do
      service.create_procedure(tenant_id: 'acct-1', actor_id: 'agent-1', procedure_name: 'Bad', tool_name: 'drop_table')
    end.to raise_error(ArgumentError, /Unsupported MCP tool/)

    degraded_registry.set('acct-deg', true)
    deg = service.create_procedure(
      tenant_id: 'acct-deg', actor_id: 'agent-1', procedure_name: 'Reset', tool_name: 'reset_password'
    )
    expect(deg[:record][:payload]['fsm_state']).to eq('dry_run_only')

    first = service.create_procedure(
      tenant_id: 'acct-1', actor_id: 'agent-1', procedure_name: 'Credit',
      tool_name: 'issue_credit', amount_cents: 1000, idempotency_key: 'idem-1'
    )
    replay = service.create_procedure(
      tenant_id: 'acct-1', actor_id: 'agent-1', procedure_name: 'Credit',
      tool_name: 'issue_credit', amount_cents: 1000, idempotency_key: 'idem-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_procedure(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    updated = service.update_procedure(
      tenant_id: 'acct-1', actor_id: 'admin-1', id: first[:record][:id], expected_version: 1, amount_cents: 9000
    )
    expect(updated[:record][:version]).to eq(2)
    expect(updated[:record][:payload]['fsm_state']).to eq('approval_required')

    expect do
      service.update_procedure(
        tenant_id: 'acct-1', actor_id: 'admin-1', id: first[:record][:id], expected_version: 1, amount_cents: 500
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_procedure(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
