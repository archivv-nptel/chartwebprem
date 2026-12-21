# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch7/f35_autonomous_agent'

RSpec.describe Chartwebprem::Batch7::F35AutonomousAgent do
  let(:tmpdir) { Dir.mktmpdir('cw_f35_spec') }
  let(:sqlite_path) { File.join(tmpdir, 'f35.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: sqlite_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after do
    FileUtils.rm_rf(tmpdir)
  end

  describe '#validate_plan_dag!' do
    it 'returns deterministic topological execution_order for a valid DAG' do
      order = service.validate_plan_dag!(
        steps: %w[observe plan execute verify],
        edges: [
          { from: 'observe', to: 'plan' },
          { from: 'plan', to: 'execute' },
          { from: 'execute', to: 'verify' }
        ]
      )
      expect(order).to eq(%w[observe plan execute verify])
    end

    it 'rejects a cyclic step graph with ArgumentError' do
      expect do
        service.validate_plan_dag!(
          steps: %w[a b c],
          edges: [
            %w[a b],
            %w[b c],
            %w[c a]
          ]
        )
      end.to raise_error(ArgumentError, /Cycle detected/)
    end

    it 'rejects unknown edge nodes with ArgumentError' do
      expect do
        service.validate_plan_dag!(
          steps: %w[a b],
          edges: [%w[a ghost]]
        )
      end.to raise_error(ArgumentError, /Unknown DAG node/)
    end

    it 'rejects plans exceeding MAX_STEPS (> 12) with ArgumentError' do
      steps = (1..(described_class::MAX_STEPS + 1)).map { |i| "step_#{i}" }
      expect do
        service.validate_plan_dag!(steps: steps, edges: [])
      end.to raise_error(ArgumentError, /exceeds MAX_STEPS/)
    end
  end

  describe 'CRUD, resilience, and tenant isolation' do
    it 'creates a run with CloudEvents 1.0 envelope and replays on Idempotency-Key' do
      first = service.create_run(
        tenant_id: 'tenant-a',
        actor_id: 'actor-1',
        goal: 'Optimize ETL latency',
        steps: %w[profile propose apply],
        edges: [%w[profile propose], %w[propose apply]],
        idempotency_key: 'idem-f35-001'
      )
      replay = service.create_run(
        tenant_id: 'tenant-a',
        actor_id: 'actor-1',
        goal: 'Optimize ETL latency',
        steps: %w[profile propose apply],
        edges: [%w[profile propose], %w[propose apply]],
        idempotency_key: 'idem-f35-001'
      )

      expect(first[:feature_id]).to eq('R21-F35')
      expect(first[:entity_key]).to eq('chartwebprem_autonomous_agent_runs_f35')
      expect(first[:record][:payload]['execution_order']).to eq(%w[profile propose apply])
      expect(first[:event]['specversion']).to eq('1.0')
      expect(first[:event]['type']).to eq(described_class::EVENT_TYPE)
      expect(replay[:record][:id]).to eq(first[:record][:id])
      expect(service.list_runs(tenant_id: 'tenant-a').length).to eq(1)
    end

    it 'forces dry_run_plan_only when tenant is in degraded mode' do
      degraded_registry.set('tenant-deg', true)
      result = service.create_run(
        tenant_id: 'tenant-deg',
        actor_id: 'actor-2',
        goal: 'Auto-scale workers',
        steps: %w[inspect plan],
        edges: [%w[inspect plan]],
        execution_mode: 'autonomous'
      )

      expect(result[:record][:payload]['execution_mode']).to eq('dry_run_plan_only')
      expect(result[:record][:payload]['degraded_mode']).to be(true)
      expect(result[:event]['data'][:degraded_mode]).to be(true)
    end

    it 'enforces optimistic locking with ConflictError on stale expected_version' do
      created = service.create_run(
        tenant_id: 'tenant-lock',
        actor_id: 'actor-1',
        goal: 'Tune cache TTL',
        steps: %w[measure adjust],
        edges: [%w[measure adjust]]
      )
      run_id = created[:record][:id]

      updated = service.update_run(
        tenant_id: 'tenant-lock',
        actor_id: 'actor-1',
        id: run_id,
        expected_version: 1,
        status: 'executing'
      )
      expect(updated[:record][:version]).to eq(2)

      expect do
        service.update_run(
          tenant_id: 'tenant-lock',
          actor_id: 'actor-1',
          id: run_id,
          expected_version: 1,
          status: 'completed'
        )
      end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)
    end

    it 'enforces cross-tenant isolation with NotFoundError' do
      created = service.create_run(
        tenant_id: 'tenant-one',
        actor_id: 'actor-1',
        goal: 'Rebalance shards',
        steps: %w[scan plan],
        edges: [%w[scan plan]]
      )
      run_id = created[:record][:id]

      expect do
        service.get_run(tenant_id: 'tenant-two', id: run_id)
      end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

      expect do
        service.delete_run(tenant_id: 'tenant-two', id: run_id)
      end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
    end

    it 'never refunds immutable usage ledger on delete' do
      created = service.create_run(
        tenant_id: 'tenant-usage',
        actor_id: 'actor-1',
        goal: 'Prune stale indexes',
        steps: %w[audit prune],
        edges: [%w[audit prune]]
      )
      usage_before_delete = service.total_usage(tenant_id: 'tenant-usage')
      expect(usage_before_delete).to eq(1)

      deleted = service.delete_run(tenant_id: 'tenant-usage', id: created[:record][:id])
      expect(deleted[:deleted]).to be(true)
      expect(service.total_usage(tenant_id: 'tenant-usage')).to eq(usage_before_delete)
    end
  end
end
