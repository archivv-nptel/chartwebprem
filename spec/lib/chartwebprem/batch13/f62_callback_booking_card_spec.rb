# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch13/f62_callback_booking_card'

RSpec.describe Chartwebprem::Batch13::F62CallbackBookingCard do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f62_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'creates a ticket-linked screen-share booking with CloudEvents 1.0 envelope' do
    res = service.create_booking(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      ticket_id: 'TKT-1001',
      booking_mode: 'screen_share',
      scheduled_at_utc: '2026-12-22T15:00:00Z',
      idempotency_key: 'idem-f62-create-1'
    )

    payload = res[:record][:payload]
    expect(res[:feature_id]).to eq('R21-F62')
    expect(payload['ticket_id']).to eq('TKT-1001')
    expect(payload['booking_mode']).to eq('screen_share')
    expect(payload['effective_state']).to eq('scheduled')
    expect(payload['requeued_to_ticket']).to be(false)
    expect(payload['embed_mode']).to eq('r18_shadow_dom_instant')
    expect(payload['degraded_mode']).to be(false)
    expect(res[:event]['specversion']).to eq('1.0')
    expect(res[:event]['type']).to eq(described_class::EVENT_TYPE)
  end

  it 'auto-requeues ticket on no_show when enabled and respects disabled requeue' do
    requeued = service.create_booking(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      ticket_id: 'TKT-1002',
      booking_mode: 'callback',
      scheduled_at_utc: '2026-12-22T16:00:00Z',
      booking_state: 'no_show',
      no_show_requeue_enabled: true
    )
    expect(requeued[:record][:payload]['effective_state']).to eq('auto_requeued')
    expect(requeued[:record][:payload]['requeued_to_ticket']).to be(true)

    no_requeue = service.create_booking(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      ticket_id: 'TKT-1003',
      booking_mode: 'callback',
      scheduled_at_utc: '2026-12-22T17:00:00Z',
      booking_state: 'no_show',
      no_show_requeue_enabled: false
    )
    expect(no_requeue[:record][:payload]['effective_state']).to eq('no_show')
    expect(no_requeue[:record][:payload]['requeued_to_ticket']).to be(false)
  end

  it 'rejects invalid booking_mode and enforces degraded mode, idempotency, locking, isolation, and immutable usage' do
    expect do
      service.create_booking(
        tenant_id: 'acct-1',
        actor_id: 'agent-1',
        ticket_id: 'TKT-bad',
        booking_mode: 'carrier_pigeon',
        scheduled_at_utc: '2026-12-22T15:00:00Z'
      )
    end.to raise_error(ArgumentError, /Unsupported booking_mode/)

    degraded_registry.set('acct-deg', true)
    deg = service.create_booking(
      tenant_id: 'acct-deg',
      actor_id: 'agent-1',
      ticket_id: 'TKT-deg',
      booking_mode: 'screen_share',
      scheduled_at_utc: '2026-12-22T18:00:00Z'
    )
    expect(deg[:record][:payload]['embed_mode']).to eq('async_slot_request')
    expect(deg[:record][:payload]['degraded_mode']).to be(true)

    first = service.create_booking(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      ticket_id: 'TKT-2001',
      booking_mode: 'callback',
      scheduled_at_utc: '2026-12-22T19:00:00Z',
      idempotency_key: 'idem-f62-replay'
    )
    replay = service.create_booking(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      ticket_id: 'TKT-2001',
      booking_mode: 'callback',
      scheduled_at_utc: '2026-12-22T19:00:00Z',
      idempotency_key: 'idem-f62-replay'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_booking(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.update_booking(
        tenant_id: 'acct-1',
        actor_id: 'agent-1',
        id: first[:record][:id],
        expected_version: 9,
        booking_state: 'completed'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    updated = service.update_booking(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      id: first[:record][:id],
      expected_version: first[:record][:version],
      booking_state: 'no_show'
    )
    expect(updated[:record][:payload]['effective_state']).to eq('auto_requeued')
    expect(updated[:record][:payload]['requeued_to_ticket']).to be(true)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_booking(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
