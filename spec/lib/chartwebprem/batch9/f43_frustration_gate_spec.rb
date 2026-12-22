# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch9/f43_frustration_gate'

RSpec.describe Chartwebprem::Batch9::F43FrustrationGate do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f43_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'keeps low-frustration non-VIP conversations on ai_agent and emits CloudEvents 1.0' do
    res = service.evaluate_ticket(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      ticket_id: 'tkt-100',
      frustration_score: 0.42,
      ai_loop_count: 1,
      vip_account: false,
      threshold: 0.75,
      max_loops: 3,
      idempotency_key: 'idem-f43-ok'
    )

    payload = res[:record][:payload]
    expect(payload['effective_score']).to eq(0.42)
    expect(payload['escalate']).to be(false)
    expect(payload['routing_target']).to eq('ai_agent')
    expect(payload['escalation_reason']).to eq('within_thresholds')
    expect(res[:event]['specversion']).to eq('1.0')
    expect(res[:event]['type']).to eq(described_class::EVENT_TYPE)
  end

  it 'applies VIP 1.25x multiplier to escalate above threshold' do
    res = service.evaluate_ticket(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      ticket_id: 'tkt-vip',
      frustration_score: 0.64,
      ai_loop_count: 0,
      vip_account: true,
      threshold: 0.75
    )

    payload = res[:record][:payload]
    expect(payload['effective_score']).to eq(0.8)
    expect(payload['escalate']).to be(true)
    expect(payload['routing_target']).to eq('human_senior_queue')
    expect(payload['escalation_reason']).to eq('frustration_threshold_exceeded')
  end

  it 'escalates when ai_loop_count reaches max_loops' do
    res = service.evaluate_ticket(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      ticket_id: 'tkt-loop',
      frustration_score: 0.2,
      ai_loop_count: 3,
      vip_account: false,
      max_loops: 3
    )

    payload = res[:record][:payload]
    expect(payload['escalate']).to be(true)
    expect(payload['routing_target']).to eq('human_senior_queue')
    expect(payload['escalation_reason']).to eq('ai_loop_limit_reached')
  end

  it 'rejects out-of-range frustration_score with ArgumentError' do
    expect do
      service.evaluate_ticket(
        tenant_id: 'acct-1',
        actor_id: 'agent-1',
        ticket_id: 'tkt-bad',
        frustration_score: 1.5
      )
    end.to raise_error(ArgumentError, /frustration_score/)

    expect do
      service.evaluate_ticket(
        tenant_id: 'acct-1',
        actor_id: 'agent-1',
        ticket_id: 'tkt-neg',
        frustration_score: -0.1
      )
    end.to raise_error(ArgumentError, /frustration_score/)
  end

  it 'forces immediate human escalation when tenant is in degraded mode' do
    degraded_registry.set('acct-deg', true)
    res = service.evaluate_ticket(
      tenant_id: 'acct-deg',
      actor_id: 'agent-1',
      ticket_id: 'tkt-deg',
      frustration_score: 0.05,
      ai_loop_count: 0,
      vip_account: false
    )

    payload = res[:record][:payload]
    expect(payload['degraded_mode']).to be(true)
    expect(payload['escalate']).to be(true)
    expect(payload['routing_target']).to eq('human_senior_queue')
    expect(payload['escalation_reason']).to eq('degraded_mode_fail_safe')
  end

  it 'enforces idempotency replay, optimistic locking, cross-tenant isolation, and immutable usage ledger' do
    first = service.evaluate_ticket(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      ticket_id: 'tkt-idem',
      frustration_score: 0.5,
      idempotency_key: 'idem-f43-1'
    )
    replay = service.evaluate_ticket(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      ticket_id: 'tkt-idem',
      frustration_score: 0.5,
      idempotency_key: 'idem-f43-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_gate(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    updated = service.update_gate(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      id: first[:record][:id],
      expected_version: 1,
      frustration_score: 0.9
    )
    expect(updated[:record][:version]).to eq(2)
    expect(updated[:record][:payload]['escalate']).to be(true)

    expect do
      service.update_gate(
        tenant_id: 'acct-1',
        actor_id: 'agent-1',
        id: first[:record][:id],
        expected_version: 1,
        frustration_score: 0.1
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    expect(usage_before).to be > 0
    service.delete_gate(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
    expect(service.list_gates(tenant_id: 'acct-1')).to eq([])
  end
end
