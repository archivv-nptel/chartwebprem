# frozen_string_literal: true

require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch11/f52_business_hours_sla_clock'

RSpec.describe Chartwebprem::Batch11::F52BusinessHoursSlaClock do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f52_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'excludes holiday and off-shift pause minutes and flags breach when effective > target' do
    holiday = service.create_clock(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      ticket_id: 'T-5201',
      timezone: 'Asia/Kolkata',
      total_elapsed_minutes: 300,
      paused_minutes: 180,
      pause_reason: 'holiday',
      sla_target_minutes: 120
    )
    expect(holiday[:record][:payload]['effective_elapsed_minutes']).to eq(120)
    expect(holiday[:record][:payload]['breached']).to be(false)
    expect(holiday[:record][:payload]['monotonic_utc_ledger']).to be(true)
    expect(holiday[:record][:payload]['dst_safe']).to be(true)
    expect(holiday[:record][:payload]['clock_mode']).to eq('follow_the_sun_business_hours')
    expect(holiday[:event]['specversion']).to eq('1.0')
    expect(holiday[:event]['type']).to eq(described_class::EVENT_TYPE)

    breached = service.update_clock(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      id: holiday[:record][:id],
      expected_version: 1,
      total_elapsed_minutes: 320,
      paused_minutes: 180,
      pause_reason: 'off_shift'
    )
    expect(breached[:record][:payload]['effective_elapsed_minutes']).to eq(140)
    expect(breached[:record][:payload]['breached']).to be(true)
    expect(breached[:record][:version]).to eq(2)
  end

  it 'rejects invalid pause windows and enforces degraded fallback, idempotency, locking, isolation, and immutable usage' do
    expect do
      service.create_clock(
        tenant_id: 'acct-1',
        actor_id: 'agent-1',
        ticket_id: 'T-5202',
        timezone: 'UTC',
        total_elapsed_minutes: 60,
        paused_minutes: 90,
        pause_reason: 'holiday',
        sla_target_minutes: 120
      )
    end.to raise_error(ArgumentError, /paused_minutes/)

    degraded_registry.set('acct-deg', true)
    deg = service.create_clock(
      tenant_id: 'acct-deg',
      actor_id: 'agent-1',
      ticket_id: 'T-5203',
      timezone: 'UTC',
      total_elapsed_minutes: 100,
      paused_minutes: 20,
      pause_reason: 'waiting_customer',
      sla_target_minutes: 90
    )
    expect(deg[:record][:payload]['clock_mode']).to eq('utc_wall_clock_fallback')
    expect(deg[:record][:payload]['degraded_mode']).to be(true)

    first = service.create_clock(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      ticket_id: 'T-5204',
      timezone: 'UTC',
      total_elapsed_minutes: 45,
      sla_target_minutes: 60,
      idempotency_key: 'idem-f52-1'
    )
    replay = service.create_clock(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      ticket_id: 'T-5204',
      timezone: 'UTC',
      total_elapsed_minutes: 45,
      sla_target_minutes: 60,
      idempotency_key: 'idem-f52-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_clock(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.update_clock(
        tenant_id: 'acct-1',
        actor_id: 'agent-1',
        id: first[:record][:id],
        expected_version: 9,
        total_elapsed_minutes: 50
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_clock(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
