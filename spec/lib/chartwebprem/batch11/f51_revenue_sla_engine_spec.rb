# frozen_string_literal: true

require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch11/f51_revenue_sla_engine'

RSpec.describe Chartwebprem::Batch11::F51RevenueSlaEngine do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f51_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'weights SLA targets by ARR tier and halves targets inside the 60-day renewal window' do
    free_res = service.create_sla_policy(
      tenant_id: 'acct-1', actor_id: 'admin-1', account_external_id: 'org-free', arr_tier: 'free', days_to_renewal: 180
    )
    expect(free_res[:record][:payload]['target_response_minutes']).to eq(240)

    vip_renewal = service.create_sla_policy(
      tenant_id: 'acct-1', actor_id: 'admin-1', account_external_id: 'org-vip', arr_tier: 'enterprise',
      days_to_renewal: 30, idempotency_key: 'idem-f51-1'
    )
    expect(vip_renewal[:record][:payload]['target_response_minutes']).to eq(7)
    expect(vip_renewal[:record][:payload]['renewal_boost_applied']).to be(true)
  end

  it 'validates tier, enforces degraded cache fallback, idempotency, locking, isolation, and immutable usage' do
    expect do
      service.create_sla_policy(tenant_id: 'acct-1', actor_id: 'admin-1', account_external_id: 'org-x', arr_tier: 'diamond')
    end.to raise_error(ArgumentError, /Unsupported arr_tier/)

    degraded_registry.set('acct-deg', true)
    deg = service.create_sla_policy(tenant_id: 'acct-deg', actor_id: 'admin-1', account_external_id: 'org-d', arr_tier: 'pro')
    expect(deg[:record][:payload]['tier_source']).to eq('cached_tier_fallback')

    first = service.create_sla_policy(
      tenant_id: 'acct-1', actor_id: 'admin-1', account_external_id: 'org-1', arr_tier: 'pro', idempotency_key: 'idem-1'
    )
    replay = service.create_sla_policy(
      tenant_id: 'acct-1', actor_id: 'admin-1', account_external_id: 'org-1', arr_tier: 'pro', idempotency_key: 'idem-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_sla_policy(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.update_sla_policy(
        tenant_id: 'acct-1', actor_id: 'admin-1', id: first[:record][:id], expected_version: 9, arr_tier: 'enterprise'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_sla_policy(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
