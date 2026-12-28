require 'rails_helper'

RSpec.describe Chartwebprem::Batch2::F09RebacTenantIsolation, type: :request do
  let(:account) { create(:account) }
  let(:tenant) { account.id.to_s }
  let(:actor) { create(:user, account: account, role: :administrator) }
  let(:repo) do
    Chartwebprem::Persistence::DomainRepository.new(account: account, user: actor, feature: 'R21-F09', signing_secret: SecureRandom.hex(32))
  end
  let(:circuit_breaker) { Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new(failure_threshold: 5, window_seconds: 30) }
  let(:rate_limiter) { Chartwebprem::RuntimePrimitives::TenantRateLimiter.new(capacity: 100, refill_per_sec: 10.0) }
  let(:service) do
    described_class.new(repo: repo, actor_id: actor.id, circuit_breaker: circuit_breaker, rate_limiter: rate_limiter)
  end

  it 'performs full OWN-19 ReBAC tuple CRUD and emits CloudEvents 1.0 envelopes' do
    created = service.create_policy(
      tenant_id: tenant,
      actor_id: actor.id,
      subject: 'user:alice',
      relation: 'viewer',
      object_type: 'document',
      object_id: 'doc-101'
    )

    expect(created).to include(feature_id: 'R21-F09', entity_key: 'chartwebprem_reliability_incidents_f09',
                               contract_version: 'contracts.auth.rebac.grpc.v1',
                               event: hash_including('specversion' => '1.0', 'type' => 'com.meridian.r21.r22_authzed_rebac_tenant_isolation.v1',
                                                     'tenantid' => tenant))

    policy_id = created[:record][:id]
    fetched = service.get_policy(tenant_id: tenant, id: policy_id)
    expect(fetched[:payload]['tuple']['subject']).to eq('user:alice')

    listed = service.list_policies(tenant_id: tenant)
    expect(listed.map { |p| p[:id] }).to include(policy_id)

    updated = service.update_policy(
      tenant_id: tenant,
      actor_id: actor.id,
      id: policy_id,
      expected_version: 1,
      subject: 'user:alice',
      relation: 'editor',
      object_type: 'document',
      object_id: 'doc-101'
    )
    expect(updated[:record]).to include(version: 2, payload: hash_including('tuple' => hash_including('relation' => 'editor')))

    usage_before_delete = service.total_usage(tenant_id: tenant)
    expect(usage_before_delete).to eq(2)

    deleted = service.delete_policy(tenant_id: tenant, id: policy_id)
    expect(deleted[:deleted]).to be(true)
    expect(service.total_usage(tenant_id: tenant)).to eq(usage_before_delete)
  end

  it 'evaluates direct and transitive permissions with cycle protection' do
    service.create_policy(
      tenant_id: tenant,
      actor_id: actor.id,
      subject: 'user:alice',
      relation: 'member',
      object_type: 'group',
      object_id: 'eng'
    )
    service.create_policy(
      tenant_id: tenant,
      actor_id: actor.id,
      subject: 'group:eng',
      relation: 'viewer',
      object_type: 'dashboard',
      object_id: 'rev-1'
    )
    %w[a b].each do |name|
      service.create_policy(tenant_id: tenant, actor_id: actor.id, subject: "group:loop-#{name}",
                            relation: 'member', object_type: 'group', object_id: name == 'a' ? 'loop-b' : 'loop-a')
    end

    direct = service.check_permission(
      tenant_id: tenant,
      subject: 'user:alice',
      relation: 'member',
      object_type: 'group',
      object_id: 'eng'
    )
    expect(direct).to include(allowed: true, direct: true, depth: 0)

    transitive = service.check_permission(
      tenant_id: tenant,
      subject: 'user:alice',
      relation: 'viewer',
      object_type: 'dashboard',
      object_id: 'rev-1'
    )
    expect(transitive).to include(allowed: true, direct: false, depth: 1)

    cyclic_denied = service.check_permission(
      tenant_id: tenant,
      subject: 'group:loop-a',
      relation: 'owner',
      object_type: 'dashboard',
      object_id: 'rev-1'
    )
    expect(cyclic_denied[:allowed]).to be(false)
    expect(cyclic_denied[:reason]).to eq('no_matching_tuple')
  end

  it 'fails closed on cross-tenant IDOR attempts and records a reliability incident' do
    denied = service.check_permission(
      tenant_id: tenant,
      requested_tenant_id: 'tenant-b',
      subject: 'user:eve',
      relation: 'viewer',
      object_type: 'document',
      object_id: 'secret-1'
    )

    expect(denied[:allowed]).to be(false)
    expect(denied[:reason]).to eq('cross_tenant_idor_denied')
    expect(denied[:incident_id]).not_to be_nil

    stored = repo.find_state(tenant_id: tenant, feature_id: 'R21-F09', id: denied[:incident_id])
    expect(stored).not_to be_nil
    expect(stored[:payload]['record_kind']).to eq('incident')
    expect(stored[:payload]['incident']['requested_tenant_id']).to eq('tenant-b')

    expect do
      service.get_policy(tenant_id: tenant, requested_tenant_id: 'tenant-b', id: 'missing')
    end.to raise_error(Chartwebprem::RuntimePrimitives::ForbiddenError)
  end

  it 'rejects invalid OWN-19 tuple schemas with ValidationError' do
    expect do
      service.create_policy(
        tenant_id: tenant,
        actor_id: actor.id,
        subject: '   ',
        relation: 'viewer',
        object_type: 'document',
        object_id: 'doc-1'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ValidationError, /OWN-19/)
  end

  it 'replays idempotent policy creation using Idempotency-Key' do
    first = service.create_policy(
      tenant_id: tenant,
      actor_id: actor.id,
      subject: 'user:bob',
      relation: 'viewer',
      object_type: 'document',
      object_id: 'doc-200',
      idempotency_key: 'idem-f09-1'
    )
    second = service.create_policy(
      tenant_id: tenant,
      actor_id: actor.id,
      subject: 'user:bob',
      relation: 'viewer',
      object_type: 'document',
      object_id: 'doc-200',
      idempotency_key: 'idem-f09-1'
    )

    expect(second[:record][:id]).to eq(first[:record][:id])
  end

  it 'raises ConflictError on optimistic locking version mismatch' do
    created = service.create_policy(
      tenant_id: tenant,
      actor_id: actor.id,
      subject: 'user:carol',
      relation: 'viewer',
      object_type: 'document',
      object_id: 'doc-300'
    )

    expect do
      service.update_policy(
        tenant_id: tenant,
        actor_id: actor.id,
        id: created[:record][:id],
        expected_version: 99,
        subject: 'user:carol',
        relation: 'editor',
        object_type: 'document',
        object_id: 'doc-300'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)
  end

  it 'trips the sliding-window circuit breaker after 5 failures in 30s and enforces rate limits' do
    5.times { circuit_breaker.record_failure('tenant-cb') }

    expect do
      service.list_policies(tenant_id: 'tenant-cb')
    end.to raise_error(Chartwebprem::RuntimePrimitives::CircuitOpenError)

    tight_limiter = Chartwebprem::RuntimePrimitives::TenantRateLimiter.new(capacity: 1, refill_per_sec: 0.01)
    limited_service = described_class.new(repo: repo, actor_id: actor.id, rate_limiter: tight_limiter)
    limited_service.list_policies(tenant_id: tenant)

    expect do
      limited_service.list_policies(tenant_id: tenant)
    end.to raise_error(Chartwebprem::RuntimePrimitives::RateLimitError)
  end

  it 'replays the transactional outbox and verifies SHA-256 payload checksums' do
    created = service.create_policy(
      tenant_id: tenant,
      actor_id: actor.id,
      subject: 'user:dave',
      relation: 'admin',
      object_type: 'workspace',
      object_id: 'ws-1'
    )

    replay = service.replay_outbox(tenant_id: tenant)
    expect(replay).to include(replayed_count: 1, valid_count: 1, corrupted_count: 0)
    expect(replay[:items].first[:id]).to eq(created[:record][:id])
    expect(replay[:items].first[:checksum_valid]).to be(true)

    row = Chartwebprem::StateRecord.find(created[:record][:id])
    row.update!(payload: row.payload.merge('payload_sha256' => '0' * 64))
    expect { service.get_policy(tenant_id: tenant, id: row.id) }.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    tampered_replay = service.replay_outbox(tenant_id: tenant)
    expect(tampered_replay[:valid_count]).to eq(0)
    expect(tampered_replay[:corrupted_count]).to eq(1)
  end
end
