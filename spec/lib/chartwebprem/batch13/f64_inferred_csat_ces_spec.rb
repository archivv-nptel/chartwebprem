# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch13/f64_inferred_csat_ces'

RSpec.describe Chartwebprem::Batch13::F64InferredCsatCes do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f64_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'computes survey-less CSAT and CES without pinging customers and emits CloudEvents 1.0' do
    res = service.create_inference(
      tenant_id: 'acct-1', actor_id: 'agent-1', conversation_id: 'conv-101',
      inferred_csat: 4.4, effort_score_ces: 2.1, idempotency_key: 'idem-f64-1'
    )
    payload = res[:record][:payload]
    expect(payload['customer_ping_sent']).to be(false)
    expect(payload['inferred_csat']).to eq(4.4)
    expect(payload['effective_csat']).to eq(4.4)
    expect(payload['effort_score_ces']).to eq(2.1)
    expect(payload['calibration_mode']).to eq('standard_r38')
    expect(payload['inference_mode']).to eq('r38_sentiment_effort')
    expect(payload['degraded_mode']).to be(false)
    expect(res[:event]['specversion']).to eq('1.0')
    expect(res[:event]['type']).to eq(described_class::EVENT_TYPE)
  end

  it 'adjusts CSAT downward with calibrated_few_shot mode when sarcasm is detected and clamps at 1.0' do
    sarcastic = service.create_inference(
      tenant_id: 'acct-1', actor_id: 'agent-1', conversation_id: 'conv-102',
      inferred_csat: 4.5, effort_score_ces: 5.0, sarcasm_detected: true
    )
    expect(sarcastic[:record][:payload]['effective_csat']).to eq(3.5)
    expect(sarcastic[:record][:payload]['calibration_mode']).to eq('calibrated_few_shot')
    expect(sarcastic[:record][:payload]['customer_ping_sent']).to be(false)

    floored = service.create_inference(
      tenant_id: 'acct-1', actor_id: 'agent-1', conversation_id: 'conv-103',
      inferred_csat: 1.4, effort_score_ces: 6.5, sarcasm_detected: true
    )
    expect(floored[:record][:payload]['effective_csat']).to eq(1.0)
  end

  it 'validates bounds, enforces degraded fallback, idempotency, locking, isolation, and immutable usage' do
    expect do
      service.create_inference(
        tenant_id: 'acct-1', actor_id: 'agent-1', conversation_id: 'conv-bad-1',
        inferred_csat: 5.5, effort_score_ces: 2.0
      )
    end.to raise_error(ArgumentError, /inferred_csat/)

    expect do
      service.create_inference(
        tenant_id: 'acct-1', actor_id: 'agent-1', conversation_id: 'conv-bad-2',
        inferred_csat: 3.0, effort_score_ces: 7.5
      )
    end.to raise_error(ArgumentError, /effort_score_ces/)

    expect do
      service.create_inference(
        tenant_id: 'acct-1', actor_id: 'agent-1', conversation_id: '  ',
        inferred_csat: 3.0, effort_score_ces: 2.0
      )
    end.to raise_error(ArgumentError, /conversation_id/)

    degraded_registry.set('acct-deg', true)
    deg = service.create_inference(
      tenant_id: 'acct-deg', actor_id: 'agent-1', conversation_id: 'conv-deg',
      inferred_csat: 3.2, effort_score_ces: 4.0
    )
    expect(deg[:record][:payload]['inference_mode']).to eq('keyword_sentiment_fallback')
    expect(deg[:record][:payload]['degraded_mode']).to be(true)

    first = service.create_inference(
      tenant_id: 'acct-1', actor_id: 'agent-1', conversation_id: 'conv-idem',
      inferred_csat: 4.0, effort_score_ces: 2.0, idempotency_key: 'idem-replay-1'
    )
    replay = service.create_inference(
      tenant_id: 'acct-1', actor_id: 'agent-1', conversation_id: 'conv-idem',
      inferred_csat: 4.0, effort_score_ces: 2.0, idempotency_key: 'idem-replay-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_inference(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.update_inference(
        tenant_id: 'acct-1', actor_id: 'agent-1', id: first[:record][:id],
        expected_version: 9, inferred_csat: 2.5
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    updated = service.update_inference(
      tenant_id: 'acct-1', actor_id: 'agent-1', id: first[:record][:id],
      expected_version: first[:record][:version], sarcasm_detected: true
    )
    expect(updated[:record][:payload]['effective_csat']).to eq(3.0)
    expect(updated[:record][:payload]['calibration_mode']).to eq('calibrated_few_shot')

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_inference(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
