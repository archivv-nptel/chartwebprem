# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch8/f37_federation_marketplace'

RSpec.describe Chartwebprem::Batch8::F37FederationMarketplace do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f37_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:secret) { 'b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6e7f8a9b0c1' }
  let(:service) do
    described_class.new(
      repo: repo,
      signing_secret_provider: -> { secret },
      degraded_registry: degraded_registry
    )
  end

  after { FileUtils.rm_rf(tmpdir) }

  it 'negotiates deterministic capability intersection, signs HMAC-SHA256 attestation, and verifies constant-time' do
    res = service.create_link(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      peer_org_id: 'partner-org-99',
      local_capabilities: %w[ticket_metrics kb_articles unsupported_local],
      peer_capabilities: %w[sla_benchmarks kb_articles ticket_metrics unsupported_peer],
      idempotency_key: 'idem-f37-1'
    )

    payload = res[:record][:payload]
    expect(payload['negotiated_capabilities']).to eq(%w[kb_articles ticket_metrics])
    expect(payload['handshake_attestation']).to match(/\A[0-9a-f]{64}\z/)
    expect(payload['link_status']).to eq('active')
    expect(res[:event]['specversion']).to eq('1.0')
    expect(res[:event]['type']).to eq(described_class::EVENT_TYPE)

    good = service.verify_handshake(
      tenant_id: 'acct-1',
      peer_org_id: 'partner-org-99',
      negotiated_capabilities: %w[ticket_metrics kb_articles],
      attestation: payload['handshake_attestation']
    )
    bad_sig = service.verify_handshake(
      tenant_id: 'acct-1',
      peer_org_id: 'partner-org-99',
      negotiated_capabilities: %w[kb_articles ticket_metrics],
      attestation: 'tampered'
    )
    bad_caps = service.verify_handshake(
      tenant_id: 'acct-1',
      peer_org_id: 'partner-org-99',
      negotiated_capabilities: %w[kb_articles sla_benchmarks],
      attestation: payload['handshake_attestation']
    )
    bad_peer = service.verify_handshake(
      tenant_id: 'acct-1',
      peer_org_id: 'evil-org',
      negotiated_capabilities: %w[kb_articles ticket_metrics],
      attestation: payload['handshake_attestation']
    )

    expect(good[:valid]).to be(true)
    expect(bad_sig[:valid]).to be(false)
    expect(bad_caps[:valid]).to be(false)
    expect(bad_peer[:valid]).to be(false)
  end

  it 'rejects disjoint capabilities and blank peer_org_id with ArgumentError' do
    expect do
      service.create_link(
        tenant_id: 'acct-1',
        actor_id: 'user-1',
        peer_org_id: 'partner-org-2',
        local_capabilities: %w[kb_articles],
        peer_capabilities: %w[sla_benchmarks]
      )
    end.to raise_error(ArgumentError, /No mutually supported capabilities/)

    expect do
      service.create_link(
        tenant_id: 'acct-1',
        actor_id: 'user-1',
        peer_org_id: '   ',
        local_capabilities: %w[kb_articles],
        peer_capabilities: %w[kb_articles]
      )
    end.to raise_error(ArgumentError, /peer_org_id cannot be blank/)
  end

  it 'blocks create_link and update_link in degraded mode with CircuitOpenError without affecting other tenants' do
    healthy = service.create_link(
      tenant_id: 'acct-ok',
      actor_id: 'user-1',
      peer_org_id: 'partner-org-5',
      local_capabilities: %w[kb_articles],
      peer_capabilities: %w[kb_articles]
    )
    expect(healthy[:record][:id]).not_to be_nil

    degraded_registry.set('acct-deg', true)
    expect do
      service.create_link(
        tenant_id: 'acct-deg',
        actor_id: 'user-1',
        peer_org_id: 'partner-org-5',
        local_capabilities: %w[kb_articles],
        peer_capabilities: %w[kb_articles]
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::CircuitOpenError)

    created_before = service.create_link(
      tenant_id: 'acct-upd',
      actor_id: 'user-1',
      peer_org_id: 'partner-org-6',
      local_capabilities: %w[kb_articles],
      peer_capabilities: %w[kb_articles]
    )
    degraded_registry.set('acct-upd', true)
    expect do
      service.update_link(
        tenant_id: 'acct-upd',
        actor_id: 'user-1',
        id: created_before[:record][:id],
        expected_version: 1,
        status: 'suspended'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::CircuitOpenError)
  end

  it 'enforces idempotency replay, optimistic locking, cross-tenant isolation, and immutable usage ledger on delete' do
    first = service.create_link(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      peer_org_id: 'partner-org-1',
      local_capabilities: %w[kb_articles ticket_metrics],
      peer_capabilities: %w[kb_articles ticket_metrics],
      idempotency_key: 'idem-link-1'
    )
    replay = service.create_link(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      peer_org_id: 'partner-org-1',
      local_capabilities: %w[kb_articles ticket_metrics],
      peer_capabilities: %w[kb_articles ticket_metrics],
      idempotency_key: 'idem-link-1'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_link(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    updated = service.update_link(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      id: first[:record][:id],
      expected_version: 1,
      status: 'suspended'
    )
    expect(updated[:record][:version]).to eq(2)
    expect(updated[:record][:payload]['link_status']).to eq('suspended')

    expect do
      service.update_link(
        tenant_id: 'acct-1',
        actor_id: 'user-1',
        id: first[:record][:id],
        expected_version: 1,
        status: 'revoked'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: 'acct-1')
    service.delete_link(tenant_id: 'acct-1', id: first[:record][:id])
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before)
    expect(usage_before).to be > 0

    expect do
      service.get_link(tenant_id: 'acct-1', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
  end
end
