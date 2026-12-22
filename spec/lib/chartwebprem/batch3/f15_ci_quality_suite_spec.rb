# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch3/f15_ci_quality_suite'

RSpec.describe Chartwebprem::Batch3::F15CiQualitySuite do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f15_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  let(:baseline_schema) do
    {
      'properties' => {
        'id' => { 'type' => 'string' },
        'status' => { 'type' => 'string' },
        'latency_ms' => { 'type' => 'number' }
      },
      'required' => %w[id status]
    }
  end

  after { FileUtils.rm_rf(tmpdir) }

  it 'creates snapshot with SHA-256 digest and CloudEvents 1.0 envelope' do
    res = service.create_snapshot(
      tenant_id: 'acct-1',
      actor_id: 'ci-bot',
      suite_name: 'nightly-contract-suite',
      baseline_schema: baseline_schema,
      candidate_schema: baseline_schema,
      load_p95_ms: 42.5,
      idempotency_key: 'idem-f15-1'
    )

    expect(res[:feature_id]).to eq('R21-F15')
    expect(res[:entity_key]).to eq('chartwebprem_ci_quality_snapshots_f15')
    expect(res[:record][:payload]['snapshot_digest']).to match(/\A[0-9a-f]{64}\z/)
    expect(res[:record][:payload]['drift']['breaking']).to be(false)
    expect(res[:event]['specversion']).to eq('1.0')
    expect(res[:event]['type']).to eq(described_class::EVENT_TYPE)
  end

  it 'detects removed fields, type changes, and newly required fields while allowing additive optional fields' do
    additive_schema = {
      'properties' => baseline_schema['properties'].merge('notes' => { 'type' => 'string' }),
      'required' => baseline_schema['required']
    }
    additive = service.detect_schema_drift(baseline_schema: baseline_schema, candidate_schema: additive_schema)
    expect(additive[:breaking]).to be(false)
    expect(additive[:drift_items].map { |d| d['kind'] }).to eq(['added_optional_field'])
    expect(additive[:schema_sha256]).to match(/\A[0-9a-f]{64}\z/)

    breaking_schema = {
      'properties' => {
        'id' => { 'type' => 'integer' },
        'status' => { 'type' => 'string' },
        'trace_id' => { 'type' => 'string' }
      },
      'required' => %w[id status trace_id]
    }
    breaking = service.detect_schema_drift(baseline_schema: baseline_schema, candidate_schema: breaking_schema)
    kinds = breaking[:drift_items].map { |d| d['kind'] }
    expect(breaking[:breaking]).to be(true)
    expect(kinds).to include('removed_field', 'type_changed', 'new_required_field')
  end

  it 'passes IDOR fuzzing on strict tenant isolation and catches simulated cross-tenant leak' do
    strict = service.run_idor_fuzz(
      tenant_ids: %w[acct-1 acct-2 acct-3],
      evaluator: ->(actor, target) { actor == target }
    )
    expect(strict[:passed]).to be(true)
    expect(strict[:total_cases]).to eq(6)
    expect(strict[:leaks]).to be_empty

    leaky = service.run_idor_fuzz(
      tenant_ids: %w[acct-1 acct-2],
      evaluator: ->(actor, target) { actor == 'acct-1' && target == 'acct-2' }
    )
    expect(leaky[:passed]).to be(false)
    expect(leaky[:total_cases]).to eq(2)
    expect(leaky[:leaks].length).to eq(1)
    expect(leaky[:leaks].first['actor_tenant']).to eq('acct-1')
    expect(leaky[:leaks].first['target_tenant']).to eq('acct-2')
  end

  it 'fails closed on breaking schema drift in evaluate_gate and supports degraded-mode fast-check fallback' do
    breaking_schema = {
      'properties' => { 'id' => { 'type' => 'string' } },
      'required' => %w[id]
    }
    failed_gate = service.evaluate_gate(
      tenant_id: 'acct-1',
      actor_id: 'ci-bot',
      baseline_schema: baseline_schema,
      candidate_schema: breaking_schema,
      tenant_ids: %w[acct-1 acct-2],
      evaluator: ->(_actor, _target) { false },
      load_p95_ms: 80.0
    )
    expect(failed_gate[:gate_passed]).to be(false)
    expect(failed_gate[:degraded_mode]).to be(false)
    expect(failed_gate[:drift][:breaking]).to be(true)

    degraded_registry.set('acct-1', true)
    fast_gate = service.evaluate_gate(
      tenant_id: 'acct-1',
      actor_id: 'ci-bot',
      baseline_schema: baseline_schema,
      candidate_schema: baseline_schema,
      tenant_ids: %w[acct-1 acct-2],
      evaluator: ->(_actor, _target) { true },
      load_p95_ms: 50.0,
      max_p95_ms: 250.0
    )
    expect(fast_gate[:degraded_mode]).to be(true)
    expect(fast_gate[:record][:payload]['gate_mode']).to eq('degraded_fast_check')
    expect(fast_gate[:idor][:skipped_degraded]).to be(true)
    expect(fast_gate[:gate_passed]).to be(true)
  end

  it 'enforces Idempotency-Key replay, optimistic locking, cross-tenant isolation, and immutable usage ledger on delete' do
    first = service.create_snapshot(
      tenant_id: 'acct-1',
      actor_id: 'ci-bot',
      suite_name: 'contract-v1',
      baseline_schema: baseline_schema,
      candidate_schema: baseline_schema,
      idempotency_key: 'idem-replay-key'
    )
    replay = service.create_snapshot(
      tenant_id: 'acct-1',
      actor_id: 'ci-bot',
      suite_name: 'contract-v1',
      baseline_schema: baseline_schema,
      candidate_schema: baseline_schema,
      idempotency_key: 'idem-replay-key'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_snapshot(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    updated = service.update_snapshot(
      tenant_id: 'acct-1',
      actor_id: 'ci-bot',
      id: first[:record][:id],
      expected_version: 1,
      suite_name: 'contract-v2'
    )
    expect(updated[:record][:version]).to eq(2)

    expect do
      service.update_snapshot(
        tenant_id: 'acct-1',
        actor_id: 'ci-bot',
        id: first[:record][:id],
        expected_version: 1,
        suite_name: 'contract-stale'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before_delete = service.total_usage(tenant_id: 'acct-1')
    expect(usage_before_delete).to be >= 2
    service.delete_snapshot(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before_delete)
  end
end
