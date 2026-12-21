require 'rails_helper'

RSpec.describe 'Chartwebprem::RuntimePrimitives' do
  # Rails can reload this namespace between request specs and unit specs.
  let(:primitives) { Chartwebprem::RuntimePrimitives }
  let(:tenant) { SecureRandom.uuid }
  let(:secret) { SecureRandom.hex(32) }

  it 'round trips authenticated ciphertext, including empty values, and rejects a wrong key' do
    ['', 'private message'].each do |text|
      encrypted = primitives.encrypt_aes_gcm(secret, text)
      expect(primitives.decrypt_aes_gcm(secret, encrypted)).to eq(text)
      expect { primitives.decrypt_aes_gcm(SecureRandom.hex(32), encrypted) }.to raise_error(OpenSSL::Cipher::CipherError)
    end
  end

  it 'validates graph shape, dependencies and bounds' do
    order = primitives.validate_dag!(nodes: %w[c b a], edges: [%w[a b], { from: 'b', to: 'c' }])
    expect(order).to eq(%w[a b c])
    [[%w[a a], []], [%w[a], [%w[a x]]], [%w[a], [nil]], [%w[a b], [%w[a b], %w[a b]]],
     [(1..129).map(&:to_s), []], [%w[a], [%w[a a]]]].each do |nodes, edges|
      expect { primitives.validate_dag!(nodes: nodes, edges: edges) }.to raise_error(primitives::ValidationError)
    end
  end

  it 'keeps tenant budgets across instances and enforces boundaries with Redis' do
    limiter = primitives::TenantRateLimiter.new(capacity: 1, refill_per_sec: 0.01)
    expect(limiter.allow?(tenant)).to be(true)
    expect(primitives::TenantRateLimiter.new(capacity: 1, refill_per_sec: 0.01).allow?(tenant)).to be(false)
    expect(limiter.allow?(SecureRandom.uuid)).to be(true)
    expect { limiter.allow?(tenant, cost: -1) }.to raise_error(ArgumentError)
  end

  it 'shares a five failure circuit and manual degradation across workers but isolates tenants' do
    breaker = primitives::TenantCircuitBreaker.new
    5.times { breaker.record_failure(tenant, now: 100) }
    expect(primitives::TenantCircuitBreaker.new.open?(tenant, now: 129)).to be(true)
    expect(breaker.open?(tenant, now: 130)).to be(false)
    expect(breaker.open?(SecureRandom.uuid, now: 110)).to be(false)
    breaker.record_success(tenant)
    expect(breaker.open?(tenant, now: 110)).to be(false)
    registry = primitives::TenantDegradedRegistry.new
    registry.set(tenant, true)
    expect(primitives::TenantDegradedRegistry.new.degraded?(tenant)).to be(true)
    registry.set(tenant, false)
    expect(registry.degraded?(tenant)).to be(false)
  end

  it 'wraps events and prevents a multiline SSE event name' do
    event = primitives.cloud_event(type: 'configured', source: '/console', subject: 'desk', tenant_id: tenant, data: {})
    expect(event).to include('specversion' => '1.0', 'tenantid' => tenant)
    expect { primitives.format_sse(event: "bad\nname", data: event) }.to raise_error(primitives::ValidationError)
  end
end
