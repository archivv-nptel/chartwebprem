# frozen_string_literal: true

require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch6/f26_email_edge'

RSpec.describe Chartwebprem::Batch6::F26EmailEdge do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f26_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:secret) { 'a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6e7f8a9b0' }
  let(:service) do
    described_class.new(
      repo: repo,
      signing_secret_provider: -> { secret },
      degraded_registry: degraded_registry
    )
  end

  after { FileUtils.rm_rf(tmpdir) }

  it 'signs HMAC-SHA256 inbound reply tokens, verifies constant-time, and hashes recipient emails' do
    res = service.create_delivery(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      sender_domain: 'support.acme.example',
      recipient_email: 'customer@example.org',
      conversation_id: 'conv-42',
      mta_sts_mode: 'enforce',
      idempotency_key: 'idem-f26-1'
    )

    p = res[:record][:payload]
    expect(p['recipient_sha256']).to match(/\A[0-9a-f]{64}\z/)
    expect(p['reply_to_address']).to include('@support.acme.example')
    expect(res[:event]['specversion']).to eq('1.0')

    good = service.verify_inbound_reply(tenant_id: 'acct-1', conversation_id: 'conv-42', reply_token: p['reply_token'])
    bad = service.verify_inbound_reply(tenant_id: 'acct-1', conversation_id: 'conv-42', reply_token: 'tampered')
    expect(good[:valid]).to be(true)
    expect(bad[:valid]).to be(false)
  end

  it 'uses deferred_queue in degraded mode and enforces validation, idempotency, locking, isolation, and immutable usage' do
    degraded_registry.set('acct-deg', true)
    deg = service.create_delivery(
      tenant_id: 'acct-deg', actor_id: 'user-1', sender_domain: 'mail.acme.example',
      recipient_email: 'a@b.co', conversation_id: 'conv-9'
    )
    expect(deg[:record][:payload]['delivery_status']).to eq('deferred_queue')
    expect(deg[:record][:payload]['degraded_mode']).to be(true)

    expect do
      service.create_delivery(
        tenant_id: 'acct-1', actor_id: 'user-1', sender_domain: 'bad domain!',
        recipient_email: 'a@b.co', conversation_id: 'conv-1'
      )
    end.to raise_error(ArgumentError, /Invalid sender_domain/)

    first = service.create_delivery(
      tenant_id: 'acct-1', actor_id: 'user-1', sender_domain: 'mail.acme.example',
      recipient_email: 'a@b.co', conversation_id: 'conv-1', idempotency_key: 'idem-1'
    )
    replay = service.create_delivery(
      tenant_id: 'acct-1', actor_id: 'user-1', sender_domain: 'mail.acme.example',
      recipient_email: 'a@b.co', conversation_id: 'conv-1', idempotency_key: 'idem-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_delivery(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    updated = service.update_delivery(
      tenant_id: 'acct-1', actor_id: 'user-1', id: first[:record][:id], expected_version: 1, status: 'delivered'
    )
    expect(updated[:record][:version]).to eq(2)

    expect do
      service.update_delivery(
        tenant_id: 'acct-1', actor_id: 'user-1', id: first[:record][:id], expected_version: 1, status: 'delivered'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_delivery(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
