# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch9/f44_citation_guard'

RSpec.describe Chartwebprem::Batch9::F44CitationGuard do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f44_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  after { FileUtils.rm_rf(tmpdir) }

  it 'approves 100% cited claims with SHA-256 audit digest and CloudEvents 1.0 envelope' do
    res = service.verify_reply(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      draft_reply: 'Refunds are processed within 5 business days and shipping is free over $50.',
      claims: [
        { 'text' => 'Refunds are processed within 5 business days', 'source_id' => 'kb-refund-101' },
        { 'text' => 'Shipping is free over $50', 'source_id' => 'kb-shipping-202' }
      ],
      verified_source_ids: %w[kb-refund-101 kb-shipping-202],
      idempotency_key: 'idem-f44-1'
    )

    p = res[:record][:payload]
    expect(p['guard_status']).to eq('approved')
    expect(p['verified_claims_count']).to eq(2)
    expect(p['unverified_claims_count']).to eq(0)
    expect(p['faithfulness_score']).to eq(1.0)
    expect(p['audit_sha256']).to match(/\A[0-9a-f]{64}\z/)
    expect(res[:event]['specversion']).to eq('1.0')
    expect(res[:event]['type']).to eq(described_class::EVENT_TYPE)
  end

  it 'blocks uncited claims as blocked_hallucination and rejects empty claims' do
    blocked = service.verify_reply(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      draft_reply: 'Refunds take 5 days and we offer lifetime warranties.',
      claims: [
        { 'text' => 'Refunds take 5 days', 'source_id' => 'kb-refund-101' },
        { 'text' => 'We offer lifetime warranties', 'source_id' => 'kb-missing-999' }
      ],
      verified_source_ids: %w[kb-refund-101]
    )

    p = blocked[:record][:payload]
    expect(p['guard_status']).to eq('blocked_hallucination')
    expect(p['verified_claims_count']).to eq(1)
    expect(p['unverified_claims_count']).to eq(1)
    expect(p['faithfulness_score']).to eq(0.5)

    expect do
      service.verify_reply(
        tenant_id: 'acct-1',
        actor_id: 'agent-1',
        draft_reply: 'Hello there.',
        claims: [],
        verified_source_ids: %w[kb-1]
      )
    end.to raise_error(ArgumentError, /claims must be a non-empty array/)
  end

  it 'enforces degraded mode blocking, idempotency, locking, isolation, and immutable usage' do
    degraded_registry.set('acct-deg', true)
    deg = service.verify_reply(
      tenant_id: 'acct-deg',
      actor_id: 'agent-1',
      draft_reply: 'Refunds take 5 days.',
      claims: [{ 'text' => 'Refunds take 5 days', 'source_id' => 'kb-refund-101' }],
      verified_source_ids: %w[kb-refund-101]
    )
    expect(deg[:record][:payload]['guard_status']).to eq('blocked_degraded_mode')
    expect(deg[:record][:payload]['degraded_mode']).to be(true)

    first = service.verify_reply(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      draft_reply: 'Order ships tomorrow.',
      claims: [{ 'text' => 'Order ships tomorrow', 'source_id' => 'kb-ship-1' }],
      verified_source_ids: %w[kb-ship-1],
      idempotency_key: 'idem-replay-1'
    )
    replay = service.verify_reply(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      draft_reply: 'Order ships tomorrow.',
      claims: [{ 'text' => 'Order ships tomorrow', 'source_id' => 'kb-ship-1' }],
      verified_source_ids: %w[kb-ship-1],
      idempotency_key: 'idem-replay-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_reply(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    updated = service.update_reply(
      tenant_id: 'acct-1',
      actor_id: 'agent-1',
      id: first[:record][:id],
      expected_version: 1,
      claims: [{ 'text' => 'Order ships tomorrow', 'source_id' => 'kb-unverified' }]
    )
    expect(updated[:record][:version]).to eq(2)
    expect(updated[:record][:payload]['guard_status']).to eq('blocked_hallucination')

    expect do
      service.update_reply(
        tenant_id: 'acct-1',
        actor_id: 'agent-1',
        id: first[:record][:id],
        expected_version: 1,
        draft_reply: 'Stale write'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_reply(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
  end
end
