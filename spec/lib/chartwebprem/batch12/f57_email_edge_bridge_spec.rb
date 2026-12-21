# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch12/f57_email_edge_bridge'

RSpec.describe Chartwebprem::Batch12::F57EmailEdgeBridge do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f57_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'delivers valid DMARC/DKIM emails with deterministic SHA-256 thread dedupe keys matching in_reply_to' do
    root = service.ingest_email(
      tenant_id: 'acct-1',
      actor_id: 'bridge-1',
      message_id: '<MSG-100@example.com>',
      sender_email: 'alice@example.com',
      subject: 'Order Inquiry'
    )
    reply = service.ingest_email(
      tenant_id: 'acct-1',
      actor_id: 'bridge-1',
      message_id: '<MSG-101@example.com>',
      sender_email: 'bob@example.com',
      subject: 'Re: Order Inquiry',
      in_reply_to: '  <msg-100@example.com>  '
    )

    expected_key = Digest::SHA256.hexdigest('<msg-100@example.com>')
    expect(root[:record][:payload]['delivery_state']).to eq('delivered_threaded')
    expect(root[:record][:payload]['thread_key_sha256']).to eq(expected_key)
    expect(reply[:record][:payload]['delivery_state']).to eq('delivered_threaded')
    expect(reply[:record][:payload]['thread_key_sha256']).to eq(expected_key)
    expect(reply[:event]['specversion']).to eq('1.0')
    expect(reply[:event]['type']).to eq(described_class::EVENT_TYPE)
  end

  it 'suppresses auto-replied loops and quarantines failed DMARC/DKIM authentication' do
    loop_res = service.ingest_email(
      tenant_id: 'acct-1',
      actor_id: 'bridge-1',
      message_id: '<AUTO-1@example.com>',
      sender_email: 'noreply@example.com',
      subject: 'Out of office',
      auto_submitted: 'auto-replied'
    )
    expect(loop_res[:record][:payload]['delivery_state']).to eq('suppressed_auto_loop')

    dkim_fail = service.ingest_email(
      tenant_id: 'acct-1',
      actor_id: 'bridge-1',
      message_id: '<SPOOF-1@example.com>',
      sender_email: 'spoof@example.com',
      subject: 'Urgent wire',
      dmarc_pass: true,
      dkim_pass: false
    )
    expect(dkim_fail[:record][:payload]['delivery_state']).to eq('quarantined_auth_failed')

    dmarc_fail = service.ingest_email(
      tenant_id: 'acct-1',
      actor_id: 'bridge-1',
      message_id: '<SPOOF-2@example.com>',
      sender_email: 'spoof@example.com',
      subject: 'Urgent wire 2',
      dmarc_pass: false,
      dkim_pass: true
    )
    expect(dmarc_fail[:record][:payload]['delivery_state']).to eq('quarantined_auth_failed')
  end

  it 'validates inputs, handles degraded mode, idempotency, locking, isolation, and immutable usage' do
    expect do
      service.ingest_email(
        tenant_id: 'acct-1',
        actor_id: 'bridge-1',
        message_id: '   ',
        sender_email: 'alice@example.com',
        subject: 'Missing ID'
      )
    end.to raise_error(ArgumentError, /message_id is required/)

    degraded_registry.set('acct-deg', true)
    deg = service.ingest_email(
      tenant_id: 'acct-deg',
      actor_id: 'bridge-1',
      message_id: '<DEG-1@example.com>',
      sender_email: 'alice@example.com',
      subject: 'Edge retry test'
    )
    expect(deg[:record][:payload]['delivery_state']).to eq('queued_edge_retry')
    expect(deg[:record][:payload]['degraded_mode']).to be(true)

    first = service.ingest_email(
      tenant_id: 'acct-1',
      actor_id: 'bridge-1',
      message_id: '<IDEM-1@example.com>',
      sender_email: 'alice@example.com',
      subject: 'Idempotent',
      idempotency_key: 'idem-f57-1'
    )
    replay = service.ingest_email(
      tenant_id: 'acct-1',
      actor_id: 'bridge-1',
      message_id: '<IDEM-1@example.com>',
      sender_email: 'alice@example.com',
      subject: 'Idempotent',
      idempotency_key: 'idem-f57-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_email(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    expect do
      service.update_email(
        tenant_id: 'acct-1',
        actor_id: 'bridge-1',
        id: first[:record][:id],
        expected_version: 9,
        subject: 'Stale write'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    updated = service.update_email(
      tenant_id: 'acct-1',
      actor_id: 'bridge-1',
      id: first[:record][:id],
      expected_version: first[:record][:version],
      auto_submitted: 'auto-generated'
    )
    expect(updated[:record][:payload]['delivery_state']).to eq('suppressed_auto_loop')

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_email(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
    expect(service.list_emails(tenant_id: 'acct-1')).to be_empty
  end
end
