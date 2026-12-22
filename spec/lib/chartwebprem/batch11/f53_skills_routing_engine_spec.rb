# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch11/f53_skills_routing_engine'

RSpec.describe Chartwebprem::Batch11::F53SkillsRoutingEngine do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f53_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  let(:candidates) do
    [
      { 'agent_id' => 'agent-us-junior', 'languages' => ['en'], 'skills' => ['general'], 'active_load' => 0, 'max_capacity' => 5 },
      { 'agent_id' => 'agent-ar-billing', 'languages' => %w[ar en], 'skills' => %w[billing disputes], 'active_load' => 2, 'max_capacity' => 5 }
    ]
  end

  after { FileUtils.rm_rf(tmpdir) }

  it 'routes Arabic billing ticket to Arabic+billing agent over junior US agent and applies age-priority boost' do
    res = service.create_route(
      tenant_id: 'acct-1',
      actor_id: 'router-1',
      ticket_id: 'T-5301',
      required_language: 'ar',
      required_skills: ['billing'],
      queue_age_minutes: 25,
      candidates: candidates,
      idempotency_key: 'idem-f53-route-1'
    )
    payload = res[:record][:payload]
    expect(payload['assigned_agent_id']).to eq('agent-ar-billing')
    expect(payload['routing_status']).to eq('assigned')
    expect(payload['age_priority_boost']).to eq(10)
    # 50 (lang) + 20 (billing) + (5-2)*5 (capacity=15) + 10 (age boost) = 95
    expect(payload['winning_score']).to eq(95)
    expect(payload['degraded_mode']).to be(false)
    expect(res[:event]['specversion']).to eq('1.0')
    expect(res[:event]['type']).to eq(described_class::EVENT_TYPE)
  end

  it 'queues ticket when all agents are at capacity' do
    full_agents = [
      { 'agent_id' => 'agent-full-1', 'languages' => ['ar'], 'skills' => ['billing'], 'active_load' => 4, 'max_capacity' => 4 },
      { 'agent_id' => 'agent-full-2', 'languages' => ['en'], 'skills' => ['billing'], 'active_load' => 5, 'max_capacity' => 5 }
    ]
    res = service.create_route(
      tenant_id: 'acct-1',
      actor_id: 'router-1',
      ticket_id: 'T-5302',
      required_language: 'ar',
      required_skills: ['billing'],
      candidates: full_agents
    )
    expect(res[:record][:payload]['assigned_agent_id']).to be_nil
    expect(res[:record][:payload]['routing_status']).to eq('queued_at_capacity')
  end

  it 'uses least_loaded_fallback in degraded mode ignoring skill scores' do
    degraded_registry.set('acct-deg', true)
    res = service.create_route(
      tenant_id: 'acct-deg',
      actor_id: 'router-1',
      ticket_id: 'T-5303',
      required_language: 'ar',
      required_skills: ['billing'],
      candidates: candidates
    )
    expect(res[:record][:payload]['assigned_agent_id']).to eq('agent-us-junior')
    expect(res[:record][:payload]['routing_status']).to eq('least_loaded_fallback')
    expect(res[:record][:payload]['degraded_mode']).to be(true)
  end

  it 'rejects empty candidates, enforces idempotency, locking, isolation, and immutable usage ledger' do
    expect do
      service.create_route(
        tenant_id: 'acct-1',
        actor_id: 'router-1',
        ticket_id: 'T-5304',
        required_language: 'ar',
        required_skills: ['billing'],
        candidates: []
      )
    end.to raise_error(ArgumentError, /candidates/)

    first = service.create_route(
      tenant_id: 'acct-1',
      actor_id: 'router-1',
      ticket_id: 'T-5305',
      required_language: 'ar',
      required_skills: ['billing'],
      candidates: candidates,
      idempotency_key: 'idem-f53-replay'
    )
    replay = service.create_route(
      tenant_id: 'acct-1',
      actor_id: 'router-1',
      ticket_id: 'T-5305',
      required_language: 'ar',
      required_skills: ['billing'],
      candidates: candidates,
      idempotency_key: 'idem-f53-replay'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_route(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    updated = service.update_route(
      tenant_id: 'acct-1',
      actor_id: 'router-1',
      id: first[:record][:id],
      expected_version: 1,
      queue_age_minutes: 30
    )
    expect(updated[:record][:version]).to eq(2)
    expect(updated[:record][:payload]['age_priority_boost']).to eq(15)

    expect do
      service.update_route(
        tenant_id: 'acct-1',
        actor_id: 'router-1',
        id: first[:record][:id],
        expected_version: 9,
        queue_age_minutes: 40
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_route(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
