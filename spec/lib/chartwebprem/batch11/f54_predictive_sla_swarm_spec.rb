# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch11/f54_predictive_sla_swarm'

RSpec.describe Chartwebprem::Batch11::F54PredictiveSlaSwarm do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f54_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'suppresses swarm outside the 15m window and triggers inside the window when probability >= 0.7' do
    suppressed = service.create_swarm(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      ticket_id: 'T-5401',
      minutes_remaining: 25,
      predicted_breach_probability: 0.92,
      manager_id: 'mgr-1'
    )
    expect(suppressed[:record][:payload]['swarm_triggered']).to be(false)
    expect(suppressed[:record][:payload]['escalation_state']).to eq('monitoring')
    expect(suppressed[:record][:payload]['alert_scope']).to eq('manager_scoped')
    expect(suppressed[:event]['specversion']).to eq('1.0')
    expect(suppressed[:event]['type']).to eq(described_class::EVENT_TYPE)

    triggered = service.create_swarm(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      ticket_id: 'T-5402',
      minutes_remaining: 15,
      predicted_breach_probability: 0.7,
      manager_id: 'mgr-1'
    )
    expect(triggered[:record][:payload]['swarm_triggered']).to be(true)
    expect(triggered[:record][:payload]['escalation_state']).to eq('swarm_active')
    expect(triggered[:record][:payload]['alert_scope']).to eq('manager_scoped')
    expect(service.list_swarms(tenant_id: 'acct-1').length).to eq(2)
  end

  it 'rejects invalid probabilities, enforces degraded threshold-only mode, idempotency, locking, isolation, and immutable usage' do
    expect do
      service.create_swarm(
        tenant_id: 'acct-1',
        actor_id: 'agent-1',
        ticket_id: 'T-5403',
        minutes_remaining: 10,
        predicted_breach_probability: 1.5,
        manager_id: 'mgr-1'
      )
    end.to raise_error(ArgumentError, /predicted_breach_probability/)

    expect do
      service.create_swarm(
        tenant_id: 'acct-1',
        actor_id: 'agent-1',
        ticket_id: 'T-5404',
        minutes_remaining: 10,
        predicted_breach_probability: -0.1,
        manager_id: 'mgr-1'
      )
    end.to raise_error(ArgumentError, /predicted_breach_probability/)

    degraded_registry.set('acct-deg', true)
    degraded_alert = service.create_swarm(
      tenant_id: 'acct-deg',
      actor_id: 'agent-1',
      ticket_id: 'T-5405',
      minutes_remaining: 10,
      predicted_breach_probability: 0.1,
      manager_id: 'mgr-2'
    )
    expect(degraded_alert[:record][:payload]['alert_mode']).to eq('threshold_only_alert')
    expect(degraded_alert[:record][:payload]['swarm_triggered']).to be(true)
    expect(degraded_alert[:record][:payload]['escalation_state']).to eq('swarm_active')

    first = service.create_swarm(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      ticket_id: 'T-5406',
      minutes_remaining: 12,
      predicted_breach_probability: 0.85,
      manager_id: 'mgr-1',
      idempotency_key: 'idem-f54-1'
    )
    replay = service.create_swarm(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      ticket_id: 'T-5406',
      minutes_remaining: 12,
      predicted_breach_probability: 0.85,
      manager_id: 'mgr-1',
      idempotency_key: 'idem-f54-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_swarm(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.update_swarm(
        tenant_id: 'acct-1',
        actor_id: 'agent-1',
        id: first[:record][:id],
        expected_version: 9,
        minutes_remaining: 5
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    updated = service.update_swarm(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      id: first[:record][:id],
      expected_version: 1,
      minutes_remaining: 30
    )
    expect(updated[:record][:version]).to eq(2)
    expect(updated[:record][:payload]['escalation_state']).to eq('monitoring')

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_swarm(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
