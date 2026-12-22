# frozen_string_literal: true

require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch13/f63_ai_qa_scorecard'

RSpec.describe Chartwebprem::Batch13::F63AiQaScorecard do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f63_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'computes weighted overall score and emits CloudEvents 1.0 envelope' do
    res = service.create_scorecard(
      tenant_id: 'acct-1',
      actor_id: 'qa-bot-1',
      ticket_id: 'tkt-100',
      agent_id: 'agent-42',
      empathy_score: 80,
      accuracy_score: 90,
      resolution_score: 84,
      compliance_score: 75,
      idempotency_key: 'idem-f63-weighted'
    )

    payload = res[:record][:payload]
    expect(payload['overall_score']).to eq(83.0)
    expect(payload['human_calibration_required']).to be(false)
    expect(payload['evaluator_mode']).to eq('r38_rubric_evaluator')
    expect(payload['degraded_mode']).to be(false)
    expect(res[:event]['specversion']).to eq('1.0')
    expect(res[:event]['type']).to eq(described_class::EVENT_TYPE)
    expect(res[:event]['tenantid']).to eq('acct-1')
  end

  it 'flags low overall score (<60) for human calibration and clears flag once calibrated' do
    low = service.create_scorecard(
      tenant_id: 'acct-1',
      actor_id: 'qa-bot-1',
      ticket_id: 'tkt-low',
      agent_id: 'agent-7',
      empathy_score: 50,
      accuracy_score: 40,
      resolution_score: 60,
      compliance_score: 50
    )

    expect(low[:record][:payload]['overall_score']).to eq(49.5)
    expect(low[:record][:payload]['human_calibrated']).to be(false)
    expect(low[:record][:payload]['human_calibration_required']).to be(true)

    calibrated = service.update_scorecard(
      tenant_id: 'acct-1',
      actor_id: 'qa-lead-1',
      id: low[:record][:id],
      expected_version: low[:record][:version],
      human_calibrated: true
    )

    expect(calibrated[:record][:payload]['human_calibrated']).to be(true)
    expect(calibrated[:record][:payload]['human_calibration_required']).to be(false)
  end

  it 'rejects out-of-range scores and switches to heuristic_rubric_only when degraded' do
    expect do
      service.create_scorecard(
        tenant_id: 'acct-1',
        actor_id: 'qa-bot-1',
        ticket_id: 'tkt-bad',
        agent_id: 'agent-9',
        empathy_score: 101,
        accuracy_score: 80,
        resolution_score: 80,
        compliance_score: 80
      )
    end.to raise_error(ArgumentError, /empathy_score/)

    degraded_registry.set('acct-deg', true)
    deg = service.create_scorecard(
      tenant_id: 'acct-deg',
      actor_id: 'qa-bot-1',
      ticket_id: 'tkt-deg',
      agent_id: 'agent-3',
      empathy_score: 70,
      accuracy_score: 70,
      resolution_score: 70,
      compliance_score: 70
    )

    expect(deg[:record][:payload]['evaluator_mode']).to eq('heuristic_rubric_only')
    expect(deg[:record][:payload]['degraded_mode']).to be(true)
  end

  it 'enforces idempotency replay, optimistic locking, cross-tenant isolation, and immutable usage ledger' do
    first = service.create_scorecard(
      tenant_id: 'acct-1',
      actor_id: 'qa-bot-1',
      ticket_id: 'tkt-idem',
      agent_id: 'agent-5',
      empathy_score: 80,
      accuracy_score: 80,
      resolution_score: 80,
      compliance_score: 80,
      idempotency_key: 'idem-f63-replay'
    )
    replay = service.create_scorecard(
      tenant_id: 'acct-1',
      actor_id: 'qa-bot-1',
      ticket_id: 'tkt-idem',
      agent_id: 'agent-5',
      empathy_score: 80,
      accuracy_score: 80,
      resolution_score: 80,
      compliance_score: 80,
      idempotency_key: 'idem-f63-replay'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_scorecard(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.update_scorecard(
        tenant_id: 'acct-1',
        actor_id: 'qa-lead-1',
        id: first[:record][:id],
        expected_version: 9,
        human_calibrated: true
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_scorecard(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
