require 'rails_helper'

RSpec.describe Chartwebprem::Batch1::F02OmnichannelInbox, type: :request do
  subject(:service) do
    described_class.new(
      repo: repo,
      circuit_breaker: circuit_breaker,
      rate_limiter: rate_limiter,
      max_inflight: max_inflight,
      chunk_bytes: 64
    )
  end

  let(:account) { create(:account) }
  let(:signing_secret) { 'k' * 40 }
  let(:circuit_breaker) { Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new(failure_threshold: 3, window_seconds: 30) }
  let(:rate_limiter) { Chartwebprem::RuntimePrimitives::TenantRateLimiter.new(capacity: 50, refill_per_sec: 1.0) }
  let(:max_inflight) { 4 }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:tenant_a) { account.id.to_s }
  let(:other) { create(:account) }
  let(:tenant_b) { other.id.to_s }
  let(:actor_a) { admin.id }
  let(:repo) do
    Chartwebprem::Persistence::DomainRepository.new(account: account, user: admin, feature: 'R21-F02', signing_secret: signing_secret)
  end

  describe 'chunked ingestion & CloudEvents 1.0' do
    %w[web whatsapp email].each do |channel|
      it "ingests a valid #{channel} message with verified SHA-256 and CloudEvent 1.0" do
        body = "Hello from #{channel} channel! " * 6
        sha = Digest::SHA256.hexdigest(body)

        result = service.create_message(
          tenant_id: tenant_a,
          actor_id: actor_a,
          channel: channel,
          body: body,
          sender: "user@#{channel}.example",
          thread_id: "thread-#{channel}",
          expected_sha256: sha,
          signing_secret: signing_secret
        )

        expect(result[:replayed]).to be(false)
        expect(result[:record][:payload]['channel']).to eq(channel)
        expect(result[:record][:payload]['checksum_sha256']).to eq(sha)
        expect(result[:ingestion][:chunks]).to be > 1
        expect(result[:event]).to include('specversion' => '1.0', 'type' => described_class::EVENT_TYPE)
        expect(result[:event]['tenantid']).to eq(tenant_a)
        expect(result[:usage_total]).to eq(1)
      end
    end

    it 'rejects mismatched expected_sha256 with a validation error' do
      expect do
        service.create_message(
          tenant_id: tenant_a,
          actor_id: actor_a,
          channel: 'web',
          body: 'tampered payload',
          expected_sha256: '0' * 64
        )
      end.to raise_error(Chartwebprem::RuntimePrimitives::ValidationError, /checksum mismatch/)
    end

    it 'rejects unsupported channel with ValidationError' do
      expect do
        service.create_message(
          tenant_id: tenant_a,
          actor_id: actor_a,
          channel: 'carrier_pigeon',
          body: 'coo'
        )
      end.to raise_error(Chartwebprem::RuntimePrimitives::ValidationError, /Unsupported channel/)
    end
  end

  describe 'adaptive backpressure' do
    let(:max_inflight) { 1 }

    it 'raises RateLimitError when max_inflight slots are saturated' do
      Chartwebprem::Batch1::InboxCapacity.with_slot(1) do
        expect do
          service.create_message(
            tenant_id: tenant_a,
            actor_id: actor_a,
            channel: 'web',
            body: 'over capacity'
          )
        end.to raise_error(Chartwebprem::RuntimePrimitives::RateLimitError, /backpressure/)
        expect(service.inflight_count).to eq(1)
      end
      expect(service.inflight_count).to eq(0)
    end
  end

  describe 'idempotency-key replay' do
    it 'returns the existing record without double-charging the usage ledger' do
      key = "idem-#{SecureRandom.hex(6)}"
      first = service.create_message(
        tenant_id: tenant_a,
        actor_id: actor_a,
        channel: 'email',
        body: 'initial email payload',
        idempotency_key: key
      )
      second = service.create_message(
        tenant_id: tenant_a,
        actor_id: actor_a,
        channel: 'email',
        body: 'initial email payload',
        idempotency_key: key
      )

      expect(first[:replayed]).to be(false)
      expect(second[:replayed]).to be(true)
      expect(second[:record][:id]).to eq(first[:record][:id])
      expect(service.total_usage(tenant_id: tenant_a)).to eq(1)
    end
  end

  describe 'optimistic locking' do
    it 'updates on matching version and raises ConflictError on stale version' do
      created = service.create_message(
        tenant_id: tenant_a,
        actor_id: actor_a,
        channel: 'whatsapp',
        body: 'v1 message'
      )
      id = created[:record][:id]

      updated = service.update_message(
        tenant_id: tenant_a,
        actor_id: actor_a,
        id: id,
        expected_version: 1,
        body: 'v2 message',
        status: 'resolved'
      )
      expect(updated[:record][:version]).to eq(2)
      expect(updated[:record][:status]).to eq('resolved')

      expect do
        service.update_message(
          tenant_id: tenant_a,
          actor_id: actor_a,
          id: id,
          expected_version: 1,
          body: 'stale write'
        )
      end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)
    end
  end

  describe 'cross-tenant isolation' do
    it 'prevents tenant B from reading, updating, or deleting tenant A records' do
      created = service.create_message(
        tenant_id: tenant_a,
        actor_id: actor_a,
        channel: 'web',
        body: 'tenant A secret'
      )
      id = created[:record][:id]

      expect { service.get_message(tenant_id: tenant_b, id: id) }
        .to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
      expect { service.update_message(tenant_id: tenant_b, actor_id: 'actor-b', id: id, expected_version: 1, body: 'hack') }
        .to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
      expect { service.delete_message(tenant_id: tenant_b, actor_id: 'actor-b', id: id) }
        .to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
      expect(service.get_message(tenant_id: tenant_a, id: id)[:payload]['body']).to eq('tenant A secret')
    end
  end

  describe 'delete semantics and immutable usage ledger' do
    it 'deletes the record without refunding usage' do
      created = service.create_message(
        tenant_id: tenant_a,
        actor_id: actor_a,
        channel: 'web',
        body: 'billable message'
      )
      id = created[:record][:id]
      expect(service.total_usage(tenant_id: tenant_a)).to eq(1)

      deletion = service.delete_message(tenant_id: tenant_a, actor_id: actor_a, id: id, signing_secret: signing_secret)
      expect(deletion[:deleted]).to be(true)
      expect(deletion[:usage_refunded]).to be(false)
      expect(deletion[:usage_total]).to eq(1)
      expect(service.total_usage(tenant_id: tenant_a)).to eq(1)
      expect { service.get_message(tenant_id: tenant_a, id: id) }
        .to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
    end
  end

  describe 'circuit breaker and rate limiter' do
    it 'trips circuit breaker after threshold failures and keeps other tenants unaffected' do
      3.times { circuit_breaker.record_failure(tenant_a) }

      expect do
        service.create_message(tenant_id: tenant_a, actor_id: actor_a, channel: 'web', body: 'blocked')
      end.to raise_error(Chartwebprem::RuntimePrimitives::CircuitOpenError)

      owner = create(:user, account: other, role: :administrator)
      storage = Chartwebprem::Persistence::DomainRepository.new(account: other, user: owner, feature: 'R21-F02', signing_secret: signing_secret)
      isolated = described_class.new(repo: storage, circuit_breaker: circuit_breaker)
      ok = isolated.create_message(tenant_id: tenant_b, actor_id: owner.id, channel: 'web', body: 'allowed')
      expect(ok[:record][:tenant_id].to_s).to eq(tenant_b)
    end

    it 'enforces per-tenant rate limiter capacity' do
      limiter = Chartwebprem::RuntimePrimitives::TenantRateLimiter.new(capacity: 1, refill_per_sec: 0.01)
      limited_service = described_class.new(repo: repo, rate_limiter: limiter)

      limited_service.create_message(tenant_id: tenant_a, actor_id: actor_a, channel: 'web', body: 'first')
      expect do
        limited_service.create_message(tenant_id: tenant_a, actor_id: actor_a, channel: 'web', body: 'second')
      end.to raise_error(Chartwebprem::RuntimePrimitives::RateLimitError)
    end
  end

  describe 'SSE progress streaming' do
    it 'emits CloudEvent 1.0 frames followed by stream.complete' do
      service.create_message(tenant_id: tenant_a, actor_id: actor_a, channel: 'web', body: 'stream me')
      sse = service.stream_events(tenant_id: tenant_a)

      expect(sse).to include('event: message.progress')
      expect(sse).to include('"specversion":"1.0"')
      expect(sse).to include('event: stream.complete')
    end
  end
end
