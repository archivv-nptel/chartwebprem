# frozen_string_literal: true

require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch16/f80_autonomous_nl_execution'

RSpec.describe Chartwebprem::Batch16::F80AutonomousNlExecution do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f80_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'enforces R38 guardrails (pii_redact_before_llm, cite_kb_required) and blocks unapproved refunds > $50' do
    ok = service.create_execution(
      tenant_id: 'acct-1', actor_id: 'agent-1', mcp_tool: 'exec_billing_or_issue_hook',
      instruction: 'Refund duplicate invoice charge', refund_usd: 25.0, idempotency_key: 'idem-f80-1'
    )
    expect(ok[:record][:payload]['pii_redact_before_llm']).to be(true)
    expect(ok[:record][:payload]['cite_kb_required']).to be(true)
    expect(ok[:record][:payload]['no_auto_refund_above_usd']).to eq(50)

    expect do
      service.create_execution(
        tenant_id: 'acct-1', actor_id: 'agent-1', mcp_tool: 'exec_billing_or_issue_hook',
        instruction: 'Large refund', refund_usd: 75.0, human_approved: false
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::AuthorizationError, /human approval/i)
  end

  it 'enforces degraded HITL mode, idempotency, locking, isolation, and immutable usage' do
    degraded_registry.set('acct-deg', true)
    deg = service.create_execution(
      tenant_id: 'acct-deg', actor_id: 'agent-1', mcp_tool: 'draft_grounded_reply',
      instruction: 'Draft billing answer'
    )
    expect(deg[:record][:payload]['execution_mode']).to eq('hitl_draft_only')

    first = service.create_execution(
      tenant_id: 'acct-1', actor_id: 'agent-1', mcp_tool: 'triage_omnichannel_thread',
      instruction: 'Triage VIP ticket', idempotency_key: 'idem-1'
    )
    replay = service.create_execution(
      tenant_id: 'acct-1', actor_id: 'agent-1', mcp_tool: 'triage_omnichannel_thread',
      instruction: 'Triage VIP ticket', idempotency_key: 'idem-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_execution(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.update_execution(
        tenant_id: 'acct-1', actor_id: 'agent-1', id: first[:record][:id], expected_version: 9, human_approved: true
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_execution(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
