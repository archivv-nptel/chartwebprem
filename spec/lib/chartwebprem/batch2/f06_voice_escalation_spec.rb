require 'rails_helper'

RSpec.describe Chartwebprem::Batch2::F06VoiceEscalation, type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:tenant_a) { account.id.to_s }
  let(:tenant_b) { create(:account).id.to_s }
  let(:actor_id) { admin.id }
  let(:signing_secret) { SecureRandom.hex(32) }
  let(:repo) do
    Chartwebprem::Persistence::DomainRepository.new(account: account, user: admin, feature: 'R21-F06', signing_secret: signing_secret)
  end
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  let(:candidates) do
    [
      { agent_id: 'ag-1', online: true, active_calls: 1, latency_ms: 40, quality_score: 0.92 },
      { agent_id: 'ag-2', online: true, active_calls: 0, latency_ms: 15, quality_score: 0.98 },
      { agent_id: 'ag-3', online: false, active_calls: 0, latency_ms: 5, quality_score: 0.99 },
      { agent_id: 'ag-4', online: true, active_calls: 2, latency_ms: 25, quality_score: 0.85 }
    ]
  end

  it 'runs predicate pushdown, bitmap intersection, and RRF fusion with CloudEvent 1.0 and SSE stream' do
    res = service.create_session(
      tenant_id: tenant_a,
      actor_id: actor_id,
      mode: 'voice_and_screen',
      conversation_id: 'conv-101',
      candidates: candidates,
      allowed_bitmap: %w[ag-1 ag-2 ag-3],
      idempotency_key: 'idem-f06-1'
    )

    ranked = res[:record][:payload]['ranked_agents']
    expect(ranked.map { |a| a['agent_id'] }).to eq(%w[ag-2 ag-1])
    expect(res[:record][:payload]['audit_checksum']).to match(/\A[0-9a-f]{64}\z/)
    expect(res[:event]['specversion']).to eq('1.0')
    expect(res[:event]['type']).to eq(described_class::EVENT_TYPE)

    sse = service.progress_stream(tenant_id: tenant_a, id: res[:record][:id])
    expect(sse).to include('event: voice_escalation.progress')
    expect(sse).to include('"stage":"awaiting_consent"')
  end

  it 'switches to deterministic fallback when tenant is in degraded mode' do
    degraded_registry.set(tenant_a, enabled: true)
    res = service.create_session(
      tenant_id: tenant_a, actor_id: actor_id, mode: 'voice',
      conversation_id: 'conv-102', candidates: candidates, allowed_bitmap: %w[ag-1 ag-2]
    )

    expect(res[:record][:payload]['degraded_mode']).to be(true)
    expect(res[:record][:payload]['planner']).to eq('deterministic_fallback')
    expect(res[:record][:payload]['ranked_agents'].first['agent_id']).to eq('ag-2')
  end

  it 'rejects unsupported escalation modes and enforces Idempotency-Key + optimistic locking + tenant isolation' do
    expect do
      service.create_session(tenant_id: tenant_a, actor_id: actor_id, mode: 'hologram', conversation_id: 'c1')
    end.to raise_error(ArgumentError, /Unsupported escalation mode/)

    first = service.create_session(
      tenant_id: tenant_a, actor_id: actor_id, mode: 'voice', conversation_id: 'c2', idempotency_key: 'idem-k'
    )
    replay = service.create_session(
      tenant_id: tenant_a, actor_id: actor_id, mode: 'voice', conversation_id: 'c2', idempotency_key: 'idem-k'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_session(tenant_id: tenant_b, id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    updated = service.update_session(
      tenant_id: tenant_a, actor_id: actor_id, id: first[:record][:id], expected_version: 1, mode: 'screen_share'
    )
    expect(updated[:record][:version]).to eq(2)

    expect do
      service.update_session(
        tenant_id: tenant_a, actor_id: actor_id, id: first[:record][:id], expected_version: 1, mode: 'voice'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)
  end

  it 'deletes session without refunding immutable usage ledger' do
    created = service.create_session(tenant_id: tenant_a, actor_id: actor_id, mode: 'voice', conversation_id: 'c3')
    expect(service.total_usage(tenant_id: tenant_a)).to eq(1)
    service.delete_session(tenant_id: tenant_a, id: created[:record][:id])
    expect(service.total_usage(tenant_id: tenant_a)).to eq(1)
  end
end
