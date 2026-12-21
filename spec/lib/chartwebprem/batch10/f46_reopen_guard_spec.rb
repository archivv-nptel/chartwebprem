# frozen_string_literal: true

require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch10/f46_reopen_guard'

RSpec.describe Chartwebprem::Batch10::F46ReopenGuard do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f46_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'enforces opt-out suppression and honest billing eligibility on confirmed_resolved vs reopened' do
    opted_out = service.create_guard(
      tenant_id: 'acct-1', actor_id: 'agent-1', ticket_id: 'T-10', customer_opted_out: true
    )
    expect(opted_out[:record][:payload]['guard_state']).to eq('suppressed_opt_out')
    expect(opted_out[:record][:payload]['billing_eligible']).to be(false)

    confirmed = service.create_guard(
      tenant_id: 'acct-1', actor_id: 'agent-1', ticket_id: 'T-11', outcome: 'confirmed_resolved', idempotency_key: 'idem-f46-1'
    )
    expect(confirmed[:record][:payload]['billing_eligible']).to be(true)

    reopened = service.update_guard(
      tenant_id: 'acct-1', actor_id: 'agent-1', id: confirmed[:record][:id], expected_version: 1, outcome: 'reopened'
    )
    expect(reopened[:record][:payload]['billing_eligible']).to be(false)
    expect(reopened[:record][:version]).to eq(2)
  end

  it 'validates window, enforces degraded pause, idempotency, locking, isolation, and immutable usage' do
    expect do
      service.create_guard(tenant_id: 'acct-1', actor_id: 'agent-1', ticket_id: 'T-12', follow_up_window_hours: 999)
    end.to raise_error(ArgumentError, /follow_up_window_hours/)

    degraded_registry.set('acct-deg', true)
    deg = service.create_guard(tenant_id: 'acct-deg', actor_id: 'agent-1', ticket_id: 'T-13')
    expect(deg[:record][:payload]['guard_state']).to eq('follow_up_paused')

    first = service.create_guard(tenant_id: 'acct-1', actor_id: 'agent-1', ticket_id: 'T-14', idempotency_key: 'idem-1')
    replay = service.create_guard(tenant_id: 'acct-1', actor_id: 'agent-1', ticket_id: 'T-14', idempotency_key: 'idem-1')
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_guard(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.update_guard(
        tenant_id: 'acct-1', actor_id: 'agent-1', id: first[:record][:id], expected_version: 9, outcome: 'reopened'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_guard(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
