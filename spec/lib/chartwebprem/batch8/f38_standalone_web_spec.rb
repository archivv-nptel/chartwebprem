# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch8/f38_standalone_web'

RSpec.describe Chartwebprem::Batch8::F38StandaloneWeb do
  let(:tmpdir) { Dir.mktmpdir('r21_f38_spec') }
  let(:db_path) { File.join(tmpdir, 'chartwebprem.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after do
    FileUtils.rm_rf(tmpdir)
  end

  it 'creates a valid L1 standalone shell with onboarding progress, WCAG AA, and standalone mode' do
    result = service.create_shell(
      tenant_id: 'tenant-a',
      actor_id: 'actor-1',
      workspace_name: 'Meridian Workspace',
      enabled_routes: described_class::REQUIRED_ROUTES,
      onboarding_total_steps: %w[connect_inbox invite_team configure_bot verify_sla],
      onboarding_completed_steps: %w[connect_inbox invite_team]
    )

    payload = result[:record][:payload]
    expect(result[:feature_id]).to eq('R21-F38')
    expect(result[:entity_key]).to eq('chartwebprem_standalone_web_shells_f38')
    expect(payload['contract_version']).to eq('contracts.ui.webshell.npm.v1')
    expect(payload['standalone_mode']).to be(true)
    expect(payload['wcag_aa_enabled']).to be(true)
    expect(payload['onboarding_progress_pct']).to eq(50.0)
    expect(payload['degraded_banner_active']).to be(false)
    expect(payload['degraded_mode']).to be(false)
    expect(result[:event]['specversion']).to eq('1.0')
    expect(result[:event]['type']).to eq('com.meridian.r21.standalone_web_application.v1')
  end

  it 'rejects shells missing the required /inbox route' do
    expect do
      service.create_shell(
        tenant_id: 'tenant-a',
        actor_id: 'actor-1',
        workspace_name: 'Incomplete Shell',
        enabled_routes: %w[/settings /contacts]
      )
    end.to raise_error(ArgumentError, %r{/inbox})
  end

  it 'rejects onboarding_completed_steps that are not a subset of onboarding_total_steps' do
    expect do
      service.create_shell(
        tenant_id: 'tenant-a',
        actor_id: 'actor-1',
        workspace_name: 'Bad Onboarding',
        enabled_routes: described_class::REQUIRED_ROUTES,
        onboarding_total_steps: %w[step_a step_b],
        onboarding_completed_steps: %w[step_a step_c]
      )
    end.to raise_error(ArgumentError, /unknown steps/)
  end

  it 'sets degraded_banner_active and degraded_mode when tenant is degraded' do
    degraded_registry.set('tenant-degraded', true)

    degraded_res = service.create_shell(
      tenant_id: 'tenant-degraded',
      actor_id: 'actor-1',
      workspace_name: 'Degraded Shell'
    )
    healthy_res = service.create_shell(
      tenant_id: 'tenant-healthy',
      actor_id: 'actor-2',
      workspace_name: 'Healthy Shell'
    )

    expect(degraded_res[:record][:payload]['degraded_banner_active']).to be(true)
    expect(degraded_res[:record][:payload]['degraded_mode']).to be(true)
    expect(healthy_res[:record][:payload]['degraded_banner_active']).to be(false)
    expect(healthy_res[:record][:payload]['degraded_mode']).to be(false)
  end

  it 'replays idempotent requests without duplicating records' do
    first = service.create_shell(
      tenant_id: 'tenant-a',
      actor_id: 'actor-1',
      workspace_name: 'Idempotent Shell',
      idempotency_key: 'idem-f38-001'
    )
    second = service.create_shell(
      tenant_id: 'tenant-a',
      actor_id: 'actor-1',
      workspace_name: 'Idempotent Shell',
      idempotency_key: 'idem-f38-001'
    )

    expect(second[:record][:id]).to eq(first[:record][:id])
    expect(service.list_shells(tenant_id: 'tenant-a').length).to eq(1)
  end

  it 'enforces optimistic locking on update and raises ConflictError on stale version' do
    created = service.create_shell(
      tenant_id: 'tenant-a',
      actor_id: 'actor-1',
      workspace_name: 'Lock Shell',
      onboarding_total_steps: 4,
      onboarding_completed_steps: 1
    )
    id = created[:record][:id]

    updated = service.update_shell(
      tenant_id: 'tenant-a',
      actor_id: 'actor-1',
      id: id,
      expected_version: 1,
      onboarding_completed_steps: 3
    )
    expect(updated[:record][:version]).to eq(2)
    expect(updated[:record][:payload]['onboarding_progress_pct']).to eq(75.0)

    expect do
      service.update_shell(
        tenant_id: 'tenant-a',
        actor_id: 'actor-1',
        id: id,
        expected_version: 1,
        onboarding_completed_steps: 4
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)
  end

  it 'isolates records across tenants' do
    created = service.create_shell(
      tenant_id: 'tenant-a',
      actor_id: 'actor-1',
      workspace_name: 'Tenant A Shell'
    )

    expect do
      service.get_shell(tenant_id: 'tenant-b', id: created[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
  end

  it 'never refunds usage ledger on delete' do
    created = service.create_shell(
      tenant_id: 'tenant-a',
      actor_id: 'actor-1',
      workspace_name: 'Billable Shell'
    )
    id = created[:record][:id]
    expect(service.total_usage(tenant_id: 'tenant-a')).to eq(1)

    deleted = service.delete_shell(tenant_id: 'tenant-a', id: id)
    expect(deleted[:deleted]).to be(true)
    expect(service.total_usage(tenant_id: 'tenant-a')).to eq(1)
  end
end
