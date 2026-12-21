# frozen_string_literal: true

require 'fileutils'
require 'securerandom'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch2/f07_csat_nps_handoff'

RSpec.describe Chartwebprem::Batch2::F07CsatNpsHandoff do
  let(:tmpdir) { Dir.mktmpdir('r21_f07_spec') }
  let(:db_path) { File.join(tmpdir, 'f07.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: db_path) }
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

  after { FileUtils.rm_rf(tmpdir) }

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
        tenant_id: 'tenant-a',
        actor_id: 'agent-1',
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
      expect(csat[:event]['specversion']).to eq('1.0')
      expect(csat[:event]['type']).to eq(described_class::EVENT_TYPE)
      expect(csat[:event]['tenantid']).to eq('tenant-a')
      expect(csat[:event]['subject']).to eq(csat[:record][:id])

      nps = service.create_handoff(
        tenant_id: 'tenant-a',
        actor_id: 'agent-1',
        survey_type: 'nps',
        score: 0,
        conversation_id: 'conv-101'
      )
      expect(nps[:record][:payload]['survey_type']).to eq('nps')
      expect(nps[:record][:payload]['score']).to eq(0)

      sse = service.progress_stream(tenant_id: 'tenant-a', id: csat[:record][:id])
      expect(sse).to include('event: handoff.transition')
      expect(sse).to include('event: handoff.status')
      expect(sse).to include(csat[:record][:id])
    end

    it 'rejects invalid survey_type and out-of-range scores with ArgumentError' do
      expect do
        service.create_handoff(
          tenant_id: 'tenant-a',
          actor_id: 'agent-1',
          survey_type: 'ces',
          score: 3,
          conversation_id: 'conv-1'
        )
      end.to raise_error(ArgumentError, /Invalid survey_type/)

      expect do
        service.create_handoff(
          tenant_id: 'tenant-a',
          actor_id: 'agent-1',
          survey_type: 'csat',
          score: 6,
          conversation_id: 'conv-2'
        )
      end.to raise_error(ArgumentError, /CSAT score/)

      expect do
        service.create_handoff(
          tenant_id: 'tenant-a',
          actor_id: 'agent-1',
          survey_type: 'nps',
          score: 11,
          conversation_id: 'conv-3'
        )
      end.to raise_error(ArgumentError, /NPS score/)
    end

    it 'rejects signing secrets shorter than 32 bytes' do
      expect do
        service.create_handoff(
          tenant_id: 'tenant-a',
          actor_id: 'agent-1',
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

  describe 'per-downstream-target circuit-breaker isolation and degraded fallback' do
    it 'isolates open circuit breaker on target A without blocking target B' do
      handoff_a = service.create_handoff(
        tenant_id: 'tenant-a',
        actor_id: 'agent-1',
        survey_type: 'csat',
        score: 4,
        conversation_id: 'conv-a',
        target: 'r22_eu'
      )
      handoff_b = service.create_handoff(
        tenant_id: 'tenant-a',
        actor_id: 'agent-1',
        survey_type: 'nps',
        score: 9,
        conversation_id: 'conv-b',
        target: 'r22_us'
      )

      first_fail = service.dispatch_handoff(
        tenant_id: 'tenant-a',
        actor_id: 'agent-1',
        id: handoff_a[:record][:id],
        simulate_failure: true
      )
      expect(first_fail[:record][:payload]['status']).to eq('retrying')

      second_fail = service.dispatch_handoff(
        tenant_id: 'tenant-a',
        actor_id: 'agent-1',
        id: handoff_a[:record][:id],
        simulate_failure: true
      )
      expect(second_fail[:record][:payload]['status']).to eq('degraded_fallback')
      expect(second_fail[:record][:payload]['degraded_mode']).to be(true)

      expect(circuit_breaker.open?(service.circuit_breaker_key('tenant-a', 'r22_eu'))).to be(true)
      expect(circuit_breaker.open?(service.circuit_breaker_key('tenant-a', 'r22_us'))).to be(false)

      ok_b = service.dispatch_handoff(
        tenant_id: 'tenant-a',
        actor_id: 'agent-1',
        id: handoff_b[:record][:id],
        simulate_failure: false
      )
      expect(ok_b[:record][:payload]['status']).to eq('delivered')
      expect(ok_b[:record][:payload]['degraded_mode']).to be(false)
    end

    it 'uses deterministic degraded fallback when tenant degraded mode is active' do
      degraded_registry.set('tenant-deg', true)
      res = service.create_handoff(
        tenant_id: 'tenant-deg',
        actor_id: 'agent-2',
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
        tenant_id: 'tenant-a',
        actor_id: 'agent-1',
        survey_type: 'csat',
        score: 5,
        conversation_id: 'conv-idem',
        idempotency_key: 'idem-f07-001'
      )
      second = service.create_handoff(
        tenant_id: 'tenant-a',
        actor_id: 'agent-1',
        survey_type: 'csat',
        score: 5,
        conversation_id: 'conv-idem',
        idempotency_key: 'idem-f07-001'
      )

      expect(second[:record][:id]).to eq(first[:record][:id])
    end

    it 'raises ConflictError on stale expected_version during update' do
      created = service.create_handoff(
        tenant_id: 'tenant-a',
        actor_id: 'agent-1',
        survey_type: 'nps',
        score: 8,
        conversation_id: 'conv-lock'
      )

      updated = service.update_handoff(
        tenant_id: 'tenant-a',
        actor_id: 'agent-1',
        id: created[:record][:id],
        expected_version: 1,
        score: 9
      )
      expect(updated[:record][:version]).to eq(2)

      expect do
        service.update_handoff(
          tenant_id: 'tenant-a',
          actor_id: 'agent-1',
          id: created[:record][:id],
          expected_version: 1,
          score: 10
        )
      end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)
    end

    it 'enforces strict cross-tenant isolation with NotFoundError' do
      created = service.create_handoff(
        tenant_id: 'tenant-a',
        actor_id: 'agent-1',
        survey_type: 'csat',
        score: 5,
        conversation_id: 'conv-iso'
      )

      expect do
        service.get_handoff(tenant_id: 'tenant-b', id: created[:record][:id])
      end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

      expect do
        service.delete_handoff(tenant_id: 'tenant-b', id: created[:record][:id])
      end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
    end

    it 'does not refund immutable usage ledger on delete' do
      created = service.create_handoff(
        tenant_id: 'tenant-ledger',
        actor_id: 'agent-1',
        survey_type: 'csat',
        score: 4,
        conversation_id: 'conv-ledger'
      )
      usage_before = service.total_usage(tenant_id: 'tenant-ledger')
      expect(usage_before).to eq(1)

      deleted = service.delete_handoff(tenant_id: 'tenant-ledger', id: created[:record][:id])
      expect(deleted[:deleted]).to be(true)
      expect(service.total_usage(tenant_id: 'tenant-ledger')).to eq(usage_before)
    end
  end
end
