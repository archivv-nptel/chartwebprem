# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch14/f66_prompt_ab_experimentation'

RSpec.describe Chartwebprem::Batch14::F66PromptAbExperimentation do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f66_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'assigns deterministic sticky SHA-256 buckets and persists CUPED variance reduction metadata' do
    expected_bucket = Digest::SHA256.hexdigest('acct-1:exp-prompt-v2:cust-42')[0, 8].to_i(16) % 100
    expected_arm = expected_bucket < 50 ? 'treatment' : 'control'

    first = service.create_experiment(
      tenant_id: 'acct-1', actor_id: 'agent-1', experiment_key: 'exp-prompt-v2',
      customer_key: 'cust-42', treatment_split_pct: 50, cuped_enabled: true
    )
    second = service.create_experiment(
      tenant_id: 'acct-1', actor_id: 'agent-1', experiment_key: 'exp-prompt-v2',
      customer_key: 'cust-42', treatment_split_pct: 50, cuped_enabled: false
    )

    expect(first[:record][:payload]['sticky_bucket']).to eq(expected_bucket)
    expect(second[:record][:payload]['sticky_bucket']).to eq(expected_bucket)
    expect(first[:record][:payload]['assigned_arm']).to eq(expected_arm)
    expect(second[:record][:payload]['assigned_arm']).to eq(expected_arm)
    expect(first[:record][:payload]['cuped_variance_reduction']).to be(true)
    expect(second[:record][:payload]['cuped_variance_reduction']).to be(false)
    expect(first[:record][:payload]['degraded_mode']).to be(false)
    expect(first[:event]['specversion']).to eq('1.0')
    expect(first[:event]['type']).to eq(described_class::EVENT_TYPE)
  end

  it 'validates experiment_key, customer_key, and treatment_split_pct bounds' do
    expect do
      service.create_experiment(
        tenant_id: 'acct-1', actor_id: 'agent-1', experiment_key: '   ', customer_key: 'cust-1'
      )
    end.to raise_error(ArgumentError, /experiment_key/)

    expect do
      service.create_experiment(
        tenant_id: 'acct-1', actor_id: 'agent-1', experiment_key: 'exp-1', customer_key: ''
      )
    end.to raise_error(ArgumentError, /customer_key/)

    [0, 100, '50', 50.5].each do |invalid_split|
      expect do
        service.create_experiment(
          tenant_id: 'acct-1', actor_id: 'agent-1', experiment_key: 'exp-1',
          customer_key: 'cust-1', treatment_split_pct: invalid_split
        )
      end.to raise_error(ArgumentError, /treatment_split_pct/)
    end
  end

  it 'forces control arm in degraded mode and enforces idempotency, locking, isolation, and immutable usage' do
    degraded_registry.set('acct-deg', true)
    deg = service.create_experiment(
      tenant_id: 'acct-deg', actor_id: 'agent-1', experiment_key: 'exp-deg',
      customer_key: 'cust-deg', treatment_split_pct: 99
    )
    expect(deg[:record][:payload]['assigned_arm']).to eq('control')
    expect(deg[:record][:payload]['degraded_mode']).to be(true)

    first = service.create_experiment(
      tenant_id: 'acct-1', actor_id: 'agent-1', experiment_key: 'exp-idem',
      customer_key: 'cust-9', treatment_split_pct: 60, idempotency_key: 'idem-f66-1'
    )
    replay = service.create_experiment(
      tenant_id: 'acct-1', actor_id: 'agent-1', experiment_key: 'exp-idem',
      customer_key: 'cust-9', treatment_split_pct: 60, idempotency_key: 'idem-f66-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_experiment(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.update_experiment(
        tenant_id: 'acct-1', actor_id: 'agent-1', id: first[:record][:id],
        expected_version: 9, treatment_split_pct: 75
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    updated = service.update_experiment(
      tenant_id: 'acct-1', actor_id: 'agent-1', id: first[:record][:id],
      expected_version: first[:record][:version], treatment_split_pct: 75, cuped_enabled: false
    )
    expect(updated[:record][:payload]['treatment_split_pct']).to eq(75)
    expect(updated[:record][:payload]['cuped_variance_reduction']).to be(false)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_experiment(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)

    expect do
      service.get_experiment(tenant_id: 'acct-1', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
  end
end
