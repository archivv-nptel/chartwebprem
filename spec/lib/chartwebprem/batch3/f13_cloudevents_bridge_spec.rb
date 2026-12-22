# frozen_string_literal: true

require 'fileutils'
require 'securerandom'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch3/f13_cloudevents_bridge'

RSpec.describe Chartwebprem::Batch3::F13CloudeventsBridge do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f13_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:signing_secret) { SecureRandom.hex(32) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) do
    described_class.new(
      repo: repo,
      signing_secret_provider: -> { signing_secret },
      degraded_registry: degraded_registry
    )
  end

  after { FileUtils.rm_rf(tmpdir) }

  it 'enqueues a strict CloudEvents 1.0 outbox envelope with SHA-256 digest and HMAC-SHA256 signature' do
    res = service.enqueue_event(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      target_url: 'https://hooks.example.com/workflows/r03',
      subject: 'workflow-run-42',
      data: { step: 'escalate', priority: 'high' },
      idempotency_key: 'idem-f13-1'
    )

    expect(res[:feature_id]).to eq(described_class::FEATURE_ID)
    expect(res[:entity_key]).to eq(described_class::ENTITY_KEY)
    expect(res[:contract_version]).to eq(described_class::CONTRACT_VERSION)
    expect(res[:delivery_status]).to eq('pending')
    expect(res[:degraded_mode]).to be(false)

    envelope = res[:event]
    expect(envelope['specversion']).to eq('1.0')
    expect(envelope['type']).to eq(described_class::EVENT_TYPE)
    expect(envelope['source']).to eq('/api/v2/chartwebprem/cloudevents-bridge')
    expect(envelope['subject']).to eq('workflow-run-42')
    expect(envelope['tenantid']).to eq('acct-1')
    expect(envelope['datacontenttype']).to eq('application/json')

    expect(res[:payload_digest]).to match(/\A[0-9a-f]{64}\z/)
    expect(res[:signature_256]).to match(/\A[0-9a-f]{64}\z/)

    expect(
      service.verify_signature(
        event_envelope: envelope,
        payload_digest: res[:payload_digest],
        signature_256: res[:signature_256]
      )
    ).to be(true)

    expect(
      service.verify_signature(
        event_envelope: envelope,
        payload_digest: res[:payload_digest],
        signature_256: '0' * 64
      )
    ).to be(false)

    sse = service.outbox_stream(tenant_id: 'acct-1', id: res[:record][:id])
    expect(sse).to include('event: cloudevents_outbox.status')
    expect(sse).to include('"delivery_status":"pending"')
  end

  it 'fails closed on non-HTTPS or invalid webhook target URLs' do
    %w[http://hooks.example.com/in ftp://hooks.example.com/in not-a-url].each do |bad_url|
      expect do
        service.enqueue_event(
          tenant_id: 'acct-1',
          actor_id: 'user-1',
          target_url: bad_url,
          subject: 'bad-target'
        )
      end.to raise_error(ArgumentError, /target_url/)
    end
  end

  it 'polls pending/retrying events in order, acknowledges delivery, and dead-letters after max attempts' do
    first = service.enqueue_event(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      target_url: 'https://hooks.example.com/a',
      subject: 'evt-1',
      max_attempts: 2
    )
    second = service.enqueue_event(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      target_url: 'https://hooks.example.com/b',
      subject: 'evt-2',
      max_attempts: 2
    )

    polled = service.poll_outbox(tenant_id: 'acct-1', limit: 25)
    expect(polled.map { |r| r[:id] }).to eq([first[:record][:id], second[:record][:id]])

    acked = service.acknowledge_delivery(
      tenant_id: 'acct-1',
      actor_id: 'worker-1',
      id: first[:record][:id],
      expected_version: 1
    )
    expect(acked[:delivery_status]).to eq('delivered')
    expect(acked[:record][:status]).to eq('delivered')

    retry1 = service.record_failure(
      tenant_id: 'acct-1',
      actor_id: 'worker-1',
      id: second[:record][:id],
      expected_version: 1,
      error_message: 'timeout'
    )
    expect(retry1[:delivery_status]).to eq('retrying')
    expect(retry1[:record][:payload]['attempts']).to eq(1)

    still_pollable = service.poll_outbox(tenant_id: 'acct-1', limit: 25)
    expect(still_pollable.map { |r| r[:id] }).to eq([second[:record][:id]])

    dead = service.record_failure(
      tenant_id: 'acct-1',
      actor_id: 'worker-1',
      id: second[:record][:id],
      expected_version: 2,
      error_message: 'http_500'
    )
    expect(dead[:delivery_status]).to eq('dead_letter')
    expect(dead[:record][:status]).to eq('dead_letter')
    expect(dead[:record][:payload]['attempts']).to eq(2)
    expect(service.poll_outbox(tenant_id: 'acct-1', limit: 25)).to be_empty
  end

  it 'buffers events deterministically in queued_degraded status when tenant is degraded' do
    degraded_registry.set('acct-1', true)

    res = service.enqueue_event(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      target_url: 'https://hooks.example.com/degraded',
      subject: 'deg-1'
    )
    expect(res[:degraded_mode]).to be(true)
    expect(res[:delivery_status]).to eq('queued_degraded')
    expect(service.poll_outbox(tenant_id: 'acct-1').map { |r| r[:id] }).to include(res[:record][:id])

    other = service.enqueue_event(
      tenant_id: 'acct-2',
      actor_id: 'user-2',
      target_url: 'https://hooks.example.com/healthy',
      subject: 'ok-1'
    )
    expect(other[:degraded_mode]).to be(false)
    expect(other[:delivery_status]).to eq('pending')
  end

  it 'enforces Idempotency-Key replay, optimistic locking, and cross-tenant isolation' do
    first = service.enqueue_event(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      target_url: 'https://hooks.example.com/idem',
      subject: 'idem-evt',
      idempotency_key: 'idem-key-1'
    )
    replay = service.enqueue_event(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      target_url: 'https://hooks.example.com/idem',
      subject: 'idem-evt',
      idempotency_key: 'idem-key-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_event(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    updated = service.update_event(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      id: first[:record][:id],
      expected_version: 1,
      data: { step: 'updated' }
    )
    expect(updated[:record][:version]).to eq(2)
    expect(updated[:event]['data']).to eq('step' => 'updated')

    expect do
      service.update_event(
        tenant_id: 'acct-1',
        actor_id: 'user-1',
        id: first[:record][:id],
        expected_version: 1,
        data: { step: 'stale' }
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)
  end

  it 'deletes an outbox event without refunding the immutable usage ledger' do
    created = service.enqueue_event(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      target_url: 'https://hooks.example.com/del',
      subject: 'del-1'
    )
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(1)

    deleted = service.delete_event(tenant_id: 'acct-1', id: created[:record][:id])
    expect(deleted[:deleted]).to be(true)
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(1)

    expect do
      service.get_event(tenant_id: 'acct-1', id: created[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
  end
end
