# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch15/f73_support_mcp_server'

RSpec.describe Chartwebprem::Batch15::F73SupportMcpServer do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f73_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'creates a zero-fee MCP tool binding with per-key RPM cap and CloudEvents 1.0 metadata' do
    res = service.create_tool_binding(
      tenant_id: 'acct-1', actor_id: 'agent-1', tool_name: 'tickets_lookup',
      r22_scope: 'tickets:read', per_key_rpm_cap: 120
    )

    payload = res[:record][:payload]
    expect(payload['contract_version']).to eq(described_class::CONTRACT_VERSION)
    expect(payload['tool_name']).to eq('tickets_lookup')
    expect(payload['r22_scope']).to eq('tickets:read')
    expect(payload['per_key_rpm_cap']).to eq(120)
    expect(payload['per_action_fee_cents']).to eq(0)
    expect(payload['mcp_mode']).to eq('full_r22_scoped_mcp')
    expect(payload['degraded_mode']).to be(false)
    expect(res[:event]['specversion']).to eq('1.0')
    expect(res[:event]['type']).to eq(described_class::EVENT_TYPE)
  end

  it 'rejects empty tool_name, unauthorized r22_scope, and invalid per_key_rpm_cap' do
    expect do
      service.create_tool_binding(
        tenant_id: 'acct-1', actor_id: 'agent-1', tool_name: '   ', r22_scope: 'tickets:read'
      )
    end.to raise_error(ArgumentError, /tool_name/)

    expect do
      service.create_tool_binding(
        tenant_id: 'acct-1', actor_id: 'agent-1', tool_name: 'admin_wipe', r22_scope: 'billing:admin'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::AuthorizationError, /r22_scope/)

    [0, -5, '60', 60.5].each do |invalid_rpm|
      expect do
        service.create_tool_binding(
          tenant_id: 'acct-1', actor_id: 'agent-1', tool_name: 'kb_search',
          r22_scope: 'kb:read', per_key_rpm_cap: invalid_rpm
        )
      end.to raise_error(ArgumentError, /per_key_rpm_cap/)
    end
  end

  it 'switches to read_only_mcp_tools in degraded mode and enforces idempotency, locking, isolation, and immutable usage' do
    degraded_registry.set('acct-deg', true)
    deg = service.create_tool_binding(
      tenant_id: 'acct-deg', actor_id: 'agent-1', tool_name: 'macro_runner',
      r22_scope: 'macros:execute'
    )
    expect(deg[:record][:payload]['mcp_mode']).to eq('read_only_mcp_tools')
    expect(deg[:record][:payload]['degraded_mode']).to be(true)
    expect(deg[:record][:payload]['per_key_rpm_cap']).to eq(60)
    expect(deg[:record][:payload]['per_action_fee_cents']).to eq(0)

    first = service.create_tool_binding(
      tenant_id: 'acct-1', actor_id: 'agent-1', tool_name: 'ticket_update',
      r22_scope: 'tickets:write', per_key_rpm_cap: 30, idempotency_key: 'idem-f73-1'
    )
    replay = service.create_tool_binding(
      tenant_id: 'acct-1', actor_id: 'agent-1', tool_name: 'ticket_update',
      r22_scope: 'tickets:write', per_key_rpm_cap: 30, idempotency_key: 'idem-f73-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_tool_binding(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.update_tool_binding(
        tenant_id: 'acct-1', actor_id: 'agent-1', id: first[:record][:id],
        expected_version: 9, per_key_rpm_cap: 90
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    updated = service.update_tool_binding(
      tenant_id: 'acct-1', actor_id: 'agent-1', id: first[:record][:id],
      expected_version: first[:record][:version], r22_scope: 'kb:read', per_key_rpm_cap: 90
    )
    expect(updated[:record][:payload]['r22_scope']).to eq('kb:read')
    expect(updated[:record][:payload]['per_key_rpm_cap']).to eq(90)
    expect(updated[:record][:payload]['per_action_fee_cents']).to eq(0)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_tool_binding(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)

    expect do
      service.get_tool_binding(tenant_id: 'acct-1', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
  end
end
