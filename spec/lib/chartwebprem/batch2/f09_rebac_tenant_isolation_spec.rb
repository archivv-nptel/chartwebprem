# frozen_string_literal: true

require 'rspec'
require 'sqlite3'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/batch2/f09_rebac_tenant_isolation'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'

RSpec.describe Chartwebprem::Batch2::F09RebacTenantIsolation do
  around do |example|
    Dir.mktmpdir do |dir|
      @sqlite_path = File.join(dir, 'f09_rebac_test.sqlite3')
      @repo = Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: @sqlite_path)
      example.run
    end
  end

  let(:circuit_breaker) { Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new(failure_threshold: 5, window_seconds: 30) }
  let(:rate_limiter) { Chartwebprem::RuntimePrimitives::TenantRateLimiter.new(capacity: 100, refill_per_sec: 10.0) }
  let(:service) do
    described_class.new(repo: @repo, circuit_breaker: circuit_breaker, rate_limiter: rate_limiter)
  end

  it 'performs full OWN-19 ReBAC tuple CRUD and emits CloudEvents 1.0 envelopes' do
    created = service.create_policy(
      tenant_id: 'tenant-a',
      actor_id: 'user-1',
      subject: 'user:alice',
      relation: 'viewer',
      object_type: 'document',
      object_id: 'doc-101'
    )

    expect(created[:feature_id]).to eq('R21-F09')
    expect(created[:entity_key]).to eq('chartwebprem_reliability_incidents_f09')
    expect(created[:contract_version]).to eq('contracts.auth.rebac.grpc.v1')
    expect(created[:event]['specversion']).to eq('1.0')
    expect(created[:event]['type']).to eq('com.meridian.r21.r22_authzed_rebac_tenant_isolation.v1')
    expect(created[:event]['tenantid']).to eq('tenant-a')

    policy_id = created[:record][:id]
    fetched = service.get_policy(tenant_id: 'tenant-a', id: policy_id)
    expect(fetched[:payload]['tuple']['subject']).to eq('user:alice')

    listed = service.list_policies(tenant_id: 'tenant-a')
    expect(listed.map { |p| p[:id] }).to include(policy_id)

    updated = service.update_policy(
      tenant_id: 'tenant-a',
      actor_id: 'user-1',
      id: policy_id,
      expected_version: 1,
      subject: 'user:alice',
      relation: 'editor',
      object_type: 'document',
      object_id: 'doc-101'
    )
    expect(updated[:record][:version]).to eq(2)
    expect(updated[:record][:payload]['tuple']['relation']).to eq('editor')

    usage_before_delete = service.total_usage(tenant_id: 'tenant-a')
    expect(usage_before_delete).to eq(2)

    deleted = service.delete_policy(tenant_id: 'tenant-a', id: policy_id)
    expect(deleted[:deleted]).to be(true)
    expect(service.total_usage(tenant_id: 'tenant-a')).to eq(usage_before_delete)
  end

  it 'evaluates direct and transitive permissions with cycle protection' do
    service.create_policy(
      tenant_id: 'tenant-a',
      actor_id: 'admin',
      subject: 'user:alice',
      relation: 'member',
      object_type: 'group',
      object_id: 'eng'
    )
    service.create_policy(
      tenant_id: 'tenant-a',
      actor_id: 'admin',
      subject: 'group:eng',
      relation: 'viewer',
      object_type: 'dashboard',
      object_id: 'rev-1'
    )
    # Introduce cycle between group:loop-a and group:loop-b
    service.create_policy(
      tenant_id: 'tenant-a',
      actor_id: 'admin',
      subject: 'group:loop-a',
      relation: 'member',
      object_type: 'group',
      object_id: 'loop-b'
    )
    service.create_policy(
      tenant_id: 'tenant-a',
      actor_id: 'admin',
      subject: 'group:loop-b',
      relation: 'member',
      object_type: 'group',
      object_id: 'loop-a'
    )

    direct = service.check_permission(
      tenant_id: 'tenant-a',
      subject: 'user:alice',
      relation: 'member',
      object_type: 'group',
      object_id: 'eng'
    )
    expect(direct[:allowed]).to be(true)
    expect(direct[:direct]).to be(true)
    expect(direct[:depth]).to eq(0)

    transitive = service.check_permission(
      tenant_id: 'tenant-a',
      subject: 'user:alice',
      relation: 'viewer',
      object_type: 'dashboard',
      object_id: 'rev-1'
    )
    expect(transitive[:allowed]).to be(true)
    expect(transitive[:direct]).to be(false)
    expect(transitive[:depth]).to eq(1)

    cyclic_denied = service.check_permission(
      tenant_id: 'tenant-a',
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
      tenant_id: 'tenant-a',
      requested_tenant_id: 'tenant-b',
      subject: 'user:eve',
      relation: 'viewer',
      object_type: 'document',
      object_id: 'secret-1'
    )

    expect(denied[:allowed]).to be(false)
    expect(denied[:reason]).to eq('cross_tenant_idor_denied')
    expect(denied[:incident_id]).not_to be_nil

    stored = @repo.find_state(tenant_id: 'tenant-a', feature_id: 'R21-F09', id: denied[:incident_id])
    expect(stored).not_to be_nil
    expect(stored[:payload]['record_kind']).to eq('incident')
    expect(stored[:payload]['incident']['requested_tenant_id']).to eq('tenant-b')

    expect do
      service.get_policy(tenant_id: 'tenant-a', requested_tenant_id: 'tenant-b', id: 'missing')
    end.to raise_error(Chartwebprem::RuntimePrimitives::ForbiddenError)
  end

  it 'rejects invalid OWN-19 tuple schemas with ValidationError' do
    expect do
      service.create_policy(
        tenant_id: 'tenant-a',
        actor_id: 'admin',
        subject: '   ',
        relation: 'viewer',
        object_type: 'document',
        object_id: 'doc-1'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ValidationError, /OWN-19/)
  end

  it 'replays idempotent policy creation using Idempotency-Key' do
    first = service.create_policy(
      tenant_id: 'tenant-a',
      actor_id: 'user-1',
      subject: 'user:bob',
      relation: 'viewer',
      object_type: 'document',
      object_id: 'doc-200',
      idempotency_key: 'idem-f09-1'
    )
    second = service.create_policy(
      tenant_id: 'tenant-a',
      actor_id: 'user-1',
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
      tenant_id: 'tenant-a',
      actor_id: 'user-1',
      subject: 'user:carol',
      relation: 'viewer',
      object_type: 'document',
      object_id: 'doc-300'
    )

    expect do
      service.update_policy(
        tenant_id: 'tenant-a',
        actor_id: 'user-1',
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

    tight_limiter = Chartwebprem::RuntimePrimitives::TenantRateLimiter.new(capacity: 1, refill_per_sec: 0.0)
    limited_service = described_class.new(repo: @repo, rate_limiter: tight_limiter)
    limited_service.list_policies(tenant_id: 'tenant-rl')

    expect do
      limited_service.list_policies(tenant_id: 'tenant-rl')
    end.to raise_error(Chartwebprem::RuntimePrimitives::RateLimitError)
  end

  it 'replays the transactional outbox and verifies SHA-256 payload checksums' do
    created = service.create_policy(
      tenant_id: 'tenant-a',
      actor_id: 'user-1',
      subject: 'user:dave',
      relation: 'admin',
      object_type: 'workspace',
      object_id: 'ws-1'
    )

    replay = service.replay_outbox(tenant_id: 'tenant-a')
    expect(replay[:replayed_count]).to eq(1)
    expect(replay[:valid_count]).to eq(1)
    expect(replay[:corrupted_count]).to eq(0)
    expect(replay[:items].first[:id]).to eq(created[:record][:id])
    expect(replay[:items].first[:checksum_valid]).to be(true)

    db = SQLite3::Database.new(@sqlite_path)
    tampered = created[:record][:payload].merge('payload_sha256' => '0' * 64)
    db.execute(
      'UPDATE chartwebprem_feature_states SET payload_json = ? WHERE id = ?',
      [JSON.generate(tampered), created[:record][:id]]
    )
    db.close

    tampered_replay = service.replay_outbox(tenant_id: 'tenant-a')
    expect(tampered_replay[:valid_count]).to eq(0)
    expect(tampered_replay[:corrupted_count]).to eq(1)
  end
end
