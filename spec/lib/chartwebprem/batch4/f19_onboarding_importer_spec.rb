# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch4/f19_onboarding_importer'

RSpec.describe Chartwebprem::Batch4::F19OnboardingImporter do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f19_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  let(:sample_rows) do
    [
      { email: 'Alice@Example.com', name: 'Alice' },
      { email: 'alice@example.com', name: 'Alice Dup' },
      { email: 'bob@example.com', name: 'Bob' },
      { email: '', name: 'Missing Email' },
      { email: 'noname@example.com', name: '   ' }
    ]
  end

  after { FileUtils.rm_rf(tmpdir) }

  it 'creates onboarding with interactive template, dry-run deduplication, and CloudEvent 1.0' do
    res = service.create_onboarding(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      workspace_name: 'Meridian Support',
      template_key: 'ecommerce_helpdesk',
      rows: sample_rows,
      idempotency_key: 'idem-f19-1'
    )

    payload = res[:record][:payload]
    summary = payload['import_summary']
    expect(res[:feature_id]).to eq('R21-F19')
    expect(res[:entity_key]).to eq('chartwebprem_onboarding_progress_f19')
    expect(payload['template_key']).to eq('ecommerce_helpdesk')
    expect(payload['stage']).to eq('welcome')
    expect(summary['total_count']).to eq(5)
    expect(summary['valid_count']).to eq(2)
    expect(summary['duplicate_count']).to eq(1)
    expect(summary['invalid_count']).to eq(2)
    expect(summary['batch_sha256']).to match(/\A[0-9a-f]{64}\z/)
    expect(res[:event]['specversion']).to eq('1.0')
    expect(res[:event]['type']).to eq('com.meridian.r21.zero_friction_importer_interactive_templates.v1')
  end

  it 'validates custom onboarding DAGs with Kahn sort and rejects cycles with ArgumentError' do
    valid_graph = {
      nodes: %w[welcome template data live],
      edges: [%w[welcome template], %w[template data], %w[data live]]
    }
    res = service.create_onboarding(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      workspace_name: 'DAG OK',
      custom_graph: valid_graph
    )
    expect(res[:record][:payload]['step_order']).to eq(%w[welcome template data live])

    cyclic_graph = {
      nodes: %w[a b c],
      edges: [%w[a b], %w[b c], %w[c a]]
    }
    expect do
      service.create_onboarding(
        tenant_id: 'acct-1',
        actor_id: 'user-1',
        workspace_name: 'DAG Cycle',
        custom_graph: cyclic_graph
      )
    end.to raise_error(ArgumentError, /Cycle/)
  end

  it 'enforces monotonic stage advancement and rejects backward jumps' do
    created = service.create_onboarding(
      tenant_id: 'acct-1', actor_id: 'user-1', workspace_name: 'Stages Test'
    )
    id = created[:record][:id]

    step1 = service.advance_stage(
      tenant_id: 'acct-1', actor_id: 'user-1', id: id, expected_version: 1, target_stage: 'template_selected'
    )
    expect(step1[:record][:payload]['stage']).to eq('template_selected')
    expect(step1[:record][:version]).to eq(2)

    step2 = service.advance_stage(
      tenant_id: 'acct-1', actor_id: 'user-1', id: id, expected_version: 2, target_stage: 'data_validated'
    )
    expect(step2[:record][:payload]['stage']).to eq('data_validated')
    expect(step2[:record][:version]).to eq(3)

    expect do
      service.advance_stage(
        tenant_id: 'acct-1', actor_id: 'user-1', id: id, expected_version: 3, target_stage: 'template_selected'
      )
    end.to raise_error(ArgumentError, /monotonically/)

    expect do
      service.advance_stage(
        tenant_id: 'acct-1', actor_id: 'user-1', id: id, expected_version: 3, target_stage: 'data_validated'
      )
    end.to raise_error(ArgumentError, /monotonically/)
  end

  it 'falls back to static template catalog in degraded mode' do
    degraded_registry.set('acct-1', true)
    res = service.create_onboarding(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      workspace_name: 'Fallback Workspace',
      template_key: 'b2b_enterprise'
    )

    payload = res[:record][:payload]
    expect(payload['degraded_mode']).to be(true)
    expect(payload['template_source']).to eq('static_fallback')
    expect(payload['template_key']).to eq('saas_support')
    expect(service.template_catalog(tenant_id: 'acct-1')['source']).to eq('static_fallback')
  end

  it 'enforces Idempotency-Key replay, optimistic locking, tenant isolation, and immutable usage' do
    first = service.create_onboarding(
      tenant_id: 'acct-1', actor_id: 'user-1', workspace_name: 'Idem WS', idempotency_key: 'idem-k'
    )
    replay = service.create_onboarding(
      tenant_id: 'acct-1', actor_id: 'user-1', workspace_name: 'Idem WS', idempotency_key: 'idem-k'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_onboarding(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    updated = service.update_onboarding(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      id: first[:record][:id],
      expected_version: 1,
      template_key: 'b2b_enterprise',
      rows: sample_rows
    )
    expect(updated[:record][:version]).to eq(2)
    expect(updated[:record][:payload]['template_key']).to eq('b2b_enterprise')

    expect do
      service.update_onboarding(
        tenant_id: 'acct-1',
        actor_id: 'user-1',
        id: first[:record][:id],
        expected_version: 1,
        template_key: 'saas_support'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_onboarding(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
