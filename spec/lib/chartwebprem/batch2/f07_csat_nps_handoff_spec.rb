require 'rails_helper'

RSpec.describe Chartwebprem::Batch2::F07CsatNpsHandoff, type: :request do
  let(:account) { create(:account) }
  let(:tenant) { account.id.to_s }
  let(:other_tenant) { create(:account).id.to_s }
  let(:actor) { create(:user, account: account, role: :administrator) }
  let(:repo) do
    Chartwebprem::Persistence::DomainRepository.new(account: account, user: actor, feature: 'R21-F07', signing_secret: signing_secret)
  end
  let(:circuit_breaker) { Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new(failure_threshold: 2, window_seconds: 30) }
  let(:rate_limiter) { Chartwebprem::RuntimePrimitives::TenantRateLimiter.new(capacity: 120, refill_per_sec: 20.0) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:signing_secret) { SecureRandom.hex(32) }
  let(:service) do
    described_class.new(
      repo: repo,
      circuit_breaker: circuit_breaker,
      rate_limiter: rate_limiter,
      degraded_registry: degraded_registry
    )
  end

  around { |example| with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => signing_secret) { example.run } }

  describe 'constants' do
    it 'exposes required R21-F07 identifiers' do
      expect(described_class::FEATURE_ID).to eq('R21-F07')
      expect(described_class::ENTITY_KEY).to eq('chartwebprem_core_f07_state_f07')
      expect(described_class::EVENT_TYPE).to eq('com.meridian.r21.csat_nps_handoff_to_r22_surveys.v1')
    end
  end

  describe '#create_handoff, CloudEvent 1.0, and #progress_stream' do
    it 'creates valid CSAT and NPS handoffs with checksummed state and SSE stream' do
      csat = service.create_handoff(
        tenant_id: tenant,
        actor_id: actor.id,
        survey_type: 'csat',
        score: 5,
        conversation_id: 'conv-100',
        comment: 'Great support',
        signing_secret: signing_secret
      )

      expect(csat[:feature_id]).to eq('R21-F07')
      expect(csat[:record][:payload]['status']).to eq('queued')
      expect(csat[:record][:payload]['state_checksum']).to match(/\A[0-9a-f]{64}\z/)
      expect(csat[:record][:payload]['state_hmac']).to match(/\A[0-9a-f]{64}\z/)
      expect(csat[:event]).to include('specversion' => '1.0', 'type' => described_class::EVENT_TYPE,
                                      'tenantid' => tenant, 'subject' => csat[:record][:id])
      sse = service.progress_stream(tenant_id: tenant, id: csat[:record][:id])
      expect(sse).to include('event: handoff.transition', 'event: handoff.status', csat[:record][:id])
    end

    it 'keeps a zero NPS score' do
      nps = service.create_handoff(
        tenant_id: tenant,
        actor_id: actor.id,
        survey_type: 'nps',
        score: 0,
        conversation_id: 'conv-101'
      )
      expect(nps[:record][:payload]['survey_type']).to eq('nps')
      expect(nps[:record][:payload]['score']).to eq(0)
    end

    it 'rejects invalid survey_type and out-of-range scores with ArgumentError' do
      expect do
        service.create_handoff(
          tenant_id: tenant,
          actor_id: actor.id,
          survey_type: 'ces',
          score: 3,
          conversation_id: 'conv-1'
        )
      end.to raise_error(ArgumentError, /Invalid survey_type/)

      expect do
        service.create_handoff(
          tenant_id: tenant,
          actor_id: actor.id,
          survey_type: 'csat',
          score: 6,
          conversation_id: 'conv-2'
        )
      end.to raise_error(ArgumentError, /CSAT score/)

      expect do
        service.create_handoff(
          tenant_id: tenant,
          actor_id: actor.id,
          survey_type: 'nps',
          score: 11,
          conversation_id: 'conv-3'
        )
      end.to raise_error(ArgumentError, /NPS score/)
    end

    it 'rejects signing secrets shorter than 32 bytes' do
      expect do
        service.create_handoff(
          tenant_id: tenant,
          actor_id: actor.id,
          survey_type: 'csat',
          score: 4,
          conversation_id: 'conv-short',
          signing_secret: 'too-short'
        )
      end.to raise_error(ArgumentError, /at least 32 bytes/)
    end
  end

  describe '#compute_backoff_schedule' do
    it 'computes deterministic SHA-256 exponential jitter bounded by max_ms' do
      first = service.compute_backoff_schedule(attempt: 2, base_ms: 200, max_ms: 2_000, seed: 's1')
      second = service.compute_backoff_schedule(attempt: 2, base_ms: 200, max_ms: 2_000, seed: 's1')
      capped = service.compute_backoff_schedule(attempt: 10, base_ms: 200, max_ms: 2_000, seed: 's1')

      expect(first).to eq(second)
      expect(first[:algorithm]).to eq('sha256_deterministic_exponential_jitter')
      expect(first[:exponential_ms]).to eq(400)
      expect(first[:delay_ms]).to be_between(200, 400)
      expect(capped[:exponential_ms]).to eq(2_000)
      expect(capped[:delay_ms]).to be <= 2_000
    end
  end

  describe 'per-target isolation' do
    it 'isolates open circuits by account and destination' do
      2.times { circuit_breaker.record_failure(service.circuit_breaker_key(tenant, 'r22_eu')) }
      input = { tenant_id: tenant, actor_id: actor.id, survey_type: 'nps', score: 7, conversation_id: 'conv-test' }
      blocked = service.create_handoff(**input, target: 'r22_eu')
      healthy = service.create_handoff(**input, target: 'r22_us')
      expect(blocked.dig(:record, :payload, 'status')).to eq('degraded_fallback')
      expect(healthy.dig(:record, :payload, 'status')).to eq('queued')
      expect(circuit_breaker.open?(service.circuit_breaker_key(other_tenant, 'r22_eu'))).to be(false)
    end

    it 'uses deterministic degraded fallback when tenant degraded mode is active' do
      degraded_registry.set(tenant, true)
      res = service.create_handoff(
        tenant_id: tenant,
        actor_id: actor.id,
        survey_type: 'csat',
        score: 3,
        conversation_id: 'conv-deg'
      )

      expect(res[:record][:payload]['status']).to eq('degraded_fallback')
      expect(res[:record][:payload]['degraded_mode']).to be(true)
      expect(res[:record][:payload]['fallback_reason']).to eq('tenant_degraded_mode')
      expect(res[:record][:payload]['backoff_schedule']).to be_a(Hash)
    end
  end

  describe 'idempotency, optimistic locking, tenant isolation, and immutable usage ledger' do
    it 'replays the same record on duplicate Idempotency-Key' do
      first = service.create_handoff(
        tenant_id: tenant,
        actor_id: actor.id,
        survey_type: 'csat',
        score: 5,
        conversation_id: 'conv-idem',
        idempotency_key: 'idem-f07-001'
      )
      second = service.create_handoff(
        tenant_id: tenant,
        actor_id: actor.id,
        survey_type: 'csat',
        score: 5,
        conversation_id: 'conv-idem',
        idempotency_key: 'idem-f07-001'
      )

      expect(second[:record][:id]).to eq(first[:record][:id])
    end

    it 'raises ConflictError on stale expected_version during update' do
      created = service.create_handoff(
        tenant_id: tenant,
        actor_id: actor.id,
        survey_type: 'nps',
        score: 8,
        conversation_id: 'conv-lock'
      )

      updated = service.update_handoff(
        tenant_id: tenant,
        actor_id: actor.id,
        id: created[:record][:id],
        expected_version: 1,
        score: 9
      )
      expect(updated[:record][:version]).to eq(2)

      expect do
        service.update_handoff(
          tenant_id: tenant,
          actor_id: actor.id,
          id: created[:record][:id],
          expected_version: 1,
          score: 10
        )
      end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)
    end

    it 'enforces strict cross-tenant isolation with NotFoundError' do
      created = service.create_handoff(
        tenant_id: tenant,
        actor_id: actor.id,
        survey_type: 'csat',
        score: 5,
        conversation_id: 'conv-iso'
      )

      expect do
        service.get_handoff(tenant_id: other_tenant, id: created[:record][:id])
      end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

      expect do
        service.delete_handoff(tenant_id: other_tenant, id: created[:record][:id])
      end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
    end

    it 'does not refund immutable usage ledger on delete' do
      created = service.create_handoff(
        tenant_id: tenant,
        actor_id: actor.id,
        survey_type: 'csat',
        score: 4,
        conversation_id: 'conv-ledger'
      )
      usage_before = service.total_usage(tenant_id: tenant)
      expect(usage_before).to eq(1)

      deleted = service.delete_handoff(tenant_id: tenant, id: created[:record][:id])
      expect(deleted[:deleted]).to be(true)
      expect(service.total_usage(tenant_id: tenant)).to eq(usage_before)
    end
  end
end
