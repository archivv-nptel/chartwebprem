# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/batch7/f32_plugin_runtime'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'

RSpec.describe Chartwebprem::Batch7::F32PluginRuntime do
  let(:tmpdir) { Dir.mktmpdir('chartwebprem_f32_') }
  let(:sqlite_path) { File.join(tmpdir, 'f32.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: sqlite_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  let(:tenant_a) { 'tenant-alpha' }
  let(:tenant_b) { 'tenant-beta' }
  let(:actor_id) { 'actor-001' }

  after do
    FileUtils.rm_rf(tmpdir)
  end

  describe '#install_extension' do
    it 'installs a valid extension, computes manifest_sha256, records usage, and emits CloudEvents 1.0' do
      result = service.install_extension(
        tenant_id: tenant_a,
        actor_id: actor_id,
        slug: 'ticket-helper',
        version: '1.2.3',
        capabilities: %w[ui_widget read_tickets],
        hooks: %w[on_ticket_open emit_summary]
      )

      expect(result[:feature_id]).to eq('R21-F32')
      expect(result[:entity_key]).to eq('chartwebprem_installed_extensions_f32')
      expect(result[:event]['specversion']).to eq('1.0')
      expect(result[:event]['type']).to eq(described_class::EVENT_TYPE)
      expect(result[:record][:version]).to eq(1)
      expect(result[:record][:payload]['manifest_sha256']).to match(/\A[0-9a-f]{64}\z/)
      expect(result[:record][:payload]['capabilities']).to eq(%w[read_tickets ui_widget])
      expect(service.total_usage(tenant_id: tenant_a)).to eq(1)
    end

    it 'rejects unapproved capabilities such as exec_shell and raw_db with ArgumentError' do
      expect do
        service.install_extension(
          tenant_id: tenant_a,
          actor_id: actor_id,
          slug: 'evil-plugin',
          version: '1.0.0',
          capabilities: %w[read_tickets exec_shell]
        )
      end.to raise_error(ArgumentError, /exec_shell/)

      expect do
        service.install_extension(
          tenant_id: tenant_a,
          actor_id: actor_id,
          slug: 'evil-db-plugin',
          version: '1.0.0',
          capabilities: %w[raw_db]
        )
      end.to raise_error(ArgumentError, /raw_db/)
    end

    it 'replays the same record when Idempotency-Key is reused' do
      first = service.install_extension(
        tenant_id: tenant_a,
        actor_id: actor_id,
        slug: 'idem-plugin',
        version: '1.0.0',
        capabilities: %w[emit_events],
        hooks: %w[on_sync],
        idempotency_key: 'idem-key-001'
      )
      second = service.install_extension(
        tenant_id: tenant_a,
        actor_id: actor_id,
        slug: 'idem-plugin',
        version: '1.0.0',
        capabilities: %w[emit_events],
        hooks: %w[on_sync],
        idempotency_key: 'idem-key-001'
      )

      expect(second[:record][:id]).to eq(first[:record][:id])
      expect(service.list_extensions(tenant_id: tenant_a).length).to eq(1)
    end
  end

  describe '#invoke_hook' do
    let(:installed) do
      service.install_extension(
        tenant_id: tenant_a,
        actor_id: actor_id,
        slug: 'hook-plugin',
        version: '2.0.0',
        capabilities: %w[write_notes],
        hooks: %w[on_ticket_created]
      )[:record]
    end

    it 'executes a declared hook in healthy mode with execution_sha256' do
      res = service.invoke_hook(
        tenant_id: tenant_a,
        id: installed[:id],
        hook_name: 'on_ticket_created',
        payload: { ticket_id: 'T-42' }
      )

      expect(res[:executed]).to be(true)
      expect(res[:degraded_mode]).to be(false)
      expect(res[:hook_name]).to eq('on_ticket_created')
      expect(res[:plugin_slug]).to eq('hook-plugin')
      expect(res[:execution_sha256]).to match(/\A[0-9a-f]{64}\z/)
    end

    it 'suspends sandbox execution when tenant is in degraded mode' do
      degraded_registry.set(tenant_a, true)

      res = service.invoke_hook(
        tenant_id: tenant_a,
        id: installed[:id],
        hook_name: 'on_ticket_created',
        payload: { ticket_id: 'T-42' }
      )

      expect(res).to eq(executed: false, degraded_mode: true, reason: 'sandbox_suspended')
    end

    it 'rejects undeclared hooks with ArgumentError' do
      expect do
        service.invoke_hook(
          tenant_id: tenant_a,
          id: installed[:id],
          hook_name: 'on_undeclared_event',
          payload: {}
        )
      end.to raise_error(ArgumentError, /not declared/)
    end
  end

  describe 'CRUD, optimistic locking, tenant isolation, and immutable usage ledger' do
    it 'enforces optimistic locking with ConflictError' do
      record = service.install_extension(
        tenant_id: tenant_a,
        actor_id: actor_id,
        slug: 'versioned-plugin',
        version: '1.0.0',
        capabilities: %w[read_tickets]
      )[:record]

      updated = service.update_extension(
        tenant_id: tenant_a,
        actor_id: actor_id,
        id: record[:id],
        expected_version: 1,
        version: '1.1.0'
      )[:record]
      expect(updated[:version]).to eq(2)
      expect(updated[:payload]['version']).to eq('1.1.0')

      expect do
        service.update_extension(
          tenant_id: tenant_a,
          actor_id: actor_id,
          id: record[:id],
          expected_version: 1,
          version: '1.2.0'
        )
      end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)
    end

    it 'isolates records across tenants with NotFoundError' do
      record = service.install_extension(
        tenant_id: tenant_a,
        actor_id: actor_id,
        slug: 'private-plugin',
        version: '1.0.0',
        capabilities: %w[ui_widget]
      )[:record]

      expect do
        service.get_extension(tenant_id: tenant_b, id: record[:id])
      end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

      expect do
        service.delete_extension(tenant_id: tenant_b, id: record[:id])
      end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
    end

    it 'never refunds usage ledger on delete_extension' do
      record = service.install_extension(
        tenant_id: tenant_a,
        actor_id: actor_id,
        slug: 'billable-plugin',
        version: '1.0.0',
        capabilities: %w[read_tickets]
      )[:record]
      usage_before = service.total_usage(tenant_id: tenant_a)
      expect(usage_before).to eq(1)

      deleted = service.delete_extension(tenant_id: tenant_a, id: record[:id])
      expect(deleted[:deleted]).to be(true)
      expect(service.total_usage(tenant_id: tenant_a)).to eq(usage_before)
    end
  end
end
