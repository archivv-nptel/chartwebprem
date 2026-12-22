# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'openssl'
require 'securerandom'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch4/f20_billing_entitlements'

RSpec.describe Chartwebprem::Batch4::F20BillingEntitlements do
  let(:tmpdir) { Dir.mktmpdir }
  let(:db_path) { File.join(tmpdir, 'f20_test.sqlite3') }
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

  def build_stripe_header(payload:, timestamp:, secret:)
    sig = OpenSSL::HMAC.hexdigest('SHA256', secret, "#{timestamp}.#{payload}")
    "t=#{timestamp},v1=#{sig}"
  end

  it 'supports entitlement CRUD and emits CloudEvents 1.0 envelopes' do
    created = service.create_entitlement(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      plan_tier: 'pro',
      stripe_customer_id: 'cus_test_123',
      overage_rate_cents: 2,
      idempotency_key: 'idem-f20-crud'
    )

    ent_id = created[:record][:id]
    expect(created[:feature_id]).to eq('R21-F20')
    expect(created[:record][:payload]['plan_tier']).to eq('pro')
    expect(created[:record][:payload]['quota_units']).to eq(50_000)
    expect(created[:record][:payload]['entitlement_sha256']).to match(/\A[0-9a-f]{64}\z/)
    expect(created[:event]['specversion']).to eq('1.0')
    expect(created[:event]['type']).to eq(described_class::EVENT_TYPE)
    expect(created[:event]['tenantid']).to eq('acct-1')

    fetched = service.get_entitlement(tenant_id: 'acct-1', id: ent_id)
    expect(fetched[:id]).to eq(ent_id)
    expect(service.list_entitlements(tenant_id: 'acct-1').map { |r| r[:id] }).to include(ent_id)

    updated = service.update_entitlement(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      id: ent_id,
      expected_version: 1,
      plan_tier: 'enterprise'
    )
    expect(updated[:record][:version]).to eq(2)
    expect(updated[:record][:payload]['quota_units']).to eq(1_000_000)

    deleted = service.delete_entitlement(tenant_id: 'acct-1', id: ent_id)
    expect(deleted[:deleted]).to be(true)
    expect do
      service.get_entitlement(tenant_id: 'acct-1', id: ent_id)
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
  end

  it 'meters windowed usage, computes overage units and cents, and never refunds on delete' do
    created = service.create_entitlement(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      plan_tier: 'free',
      overage_rate_cents: 5
    )
    ent_id = created[:record][:id]

    within_quota = service.meter_usage(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      id: ent_id,
      units: 700,
      operation: 'api_call'
    )
    expect(within_quota[:total_units]).to eq(700)
    expect(within_quota[:overage_units]).to eq(0)
    expect(within_quota[:overage_cents]).to eq(0)
    expect(within_quota[:quota_exceeded]).to be(false)

    over_quota = service.meter_usage(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      id: ent_id,
      units: 500,
      operation: 'api_call'
    )
    expect(over_quota[:total_units]).to eq(1_200)
    expect(over_quota[:quota_units]).to eq(1_000)
    expect(over_quota[:overage_units]).to eq(200)
    expect(over_quota[:overage_cents]).to eq(1_000)
    expect(over_quota[:quota_exceeded]).to be(true)
    expect(over_quota[:event]['specversion']).to eq('1.0')

    usage_before_delete = service.total_usage(tenant_id: 'acct-1')
    service.delete_entitlement(tenant_id: 'acct-1', id: ent_id)
    expect(service.total_usage(tenant_id: 'acct-1')).to eq(usage_before_delete)
  end

  it 'verifies valid Stripe HMAC-SHA256 signatures and rejects tampered or stale headers' do
    payload = JSON.generate({ id: 'evt_123', type: 'invoice.paid' })
    now = Time.now.utc.to_i
    valid_header = build_stripe_header(payload: payload, timestamp: now, secret: signing_secret)

    res = service.verify_stripe_signature!(payload: payload, signature_header: valid_header, tolerance_seconds: 300, now: now)
    expect(res[:verified]).to be(true)
    expect(res[:timestamp]).to eq(now)

    tampered_header = "t=#{now},v1=#{'0' * 64}"
    expect do
      service.verify_stripe_signature!(payload: payload, signature_header: tampered_header, tolerance_seconds: 300, now: now)
    end.to raise_error(Chartwebprem::RuntimePrimitives::ValidationError, /Invalid Stripe webhook signature/)

    stale_header = build_stripe_header(payload: payload, timestamp: now - 600, secret: signing_secret)
    expect do
      service.verify_stripe_signature!(payload: payload, signature_header: stale_header, tolerance_seconds: 300, now: now)
    end.to raise_error(Chartwebprem::RuntimePrimitives::ValidationError, /timestamp outside tolerance/)

    expect do
      service.verify_stripe_signature!(payload: payload, signature_header: 'bad-header', tolerance_seconds: 300, now: now)
    end.to raise_error(Chartwebprem::RuntimePrimitives::ValidationError, /Malformed Stripe signature header/)
  end

  it 'returns cached entitlement fallback in degraded mode' do
    created = service.create_entitlement(tenant_id: 'acct-1', actor_id: 'user-1', plan_tier: 'pro')
    ent_id = created[:record][:id]

    degraded_registry.set('acct-1', true)
    fetched = service.get_entitlement(tenant_id: 'acct-1', id: ent_id)
    expect(fetched[:payload]['degraded_mode']).to be(true)
    expect(fetched[:payload]['fallback_source']).to eq('cached_entitlement')
    expect(fetched[:payload]['plan_tier']).to eq('pro')
  end

  it 'rejects invalid plan tiers and enforces idempotency, optimistic locking, and tenant isolation' do
    expect do
      service.create_entitlement(tenant_id: 'acct-1', actor_id: 'user-1', plan_tier: 'platinum')
    end.to raise_error(ArgumentError, /Unsupported plan_tier/)

    first = service.create_entitlement(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      plan_tier: 'free',
      idempotency_key: 'idem-f20-replay'
    )
    replay = service.create_entitlement(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      plan_tier: 'free',
      idempotency_key: 'idem-f20-replay'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_entitlement(tenant_id: 'acct-2', id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    updated = service.update_entitlement(
      tenant_id: 'acct-1',
      actor_id: 'user-1',
      id: first[:record][:id],
      expected_version: 1,
      plan_tier: 'pro'
    )
    expect(updated[:record][:version]).to eq(2)

    expect do
      service.update_entitlement(
        tenant_id: 'acct-1',
        actor_id: 'user-1',
        id: first[:record][:id],
        expected_version: 1,
        plan_tier: 'enterprise'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)
  end
end
