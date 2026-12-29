require 'rails_helper'

RSpec.describe Chartwebprem::Batch3::F11TelemetrySlo, type: :request do
  let(:account) { create(:account) }
  let(:tenant_a) { account.id.to_s }
  let(:tenant_b) { create(:account).id.to_s }
  let(:actor_id) { create(:user, account: account, role: :administrator).id }
  let(:repo) do
    Chartwebprem::Persistence::DomainRepository.new(account: account, user: User.find(actor_id), feature: 'R21-F11',
                                                    signing_secret: SecureRandom.hex(32))
  end
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  let(:traces) do
    [
      { trace_id: 'tr-err', status: 'error', latency_ms: 40, cost_usd: 0.001 },
      { trace_id: 'tr-slow', status: 'ok', latency_ms: 950, cost_usd: 0.002 },
      { trace_id: 'tr-cost', status: 'ok', latency_ms: 30, cost_usd: 0.25 },
      { trace_id: 'tr-ok', status: 'ok', latency_ms: 20, cost_usd: 0.001 }
    ]
  end

  it 'preserves 100% of error, high-latency, and cost-anomaly traces and computes SLO burn rate' do
    res = service.create_window(
      tenant_id: tenant_a,
      actor_id: actor_id,
      service_name: 'chatwoot-api',
      head_sample_rate: 0.0,
      latency_threshold_ms: 500.0,
      cost_threshold_usd: 0.05,
      target_availability: 0.99,
      traces: traces,
      idempotency_key: 'idem-f11-1'
    )

    kept = res[:record][:payload]['kept_traces']
    expect(kept.map { |t| t['trace_id'] }).to eq(%w[tr-err tr-slow tr-cost])
    expect(kept.map { |t| t['sampling_reason'] }).to eq(%w[tail_error tail_high_latency tail_cost_anomaly])
    expect(res[:record][:payload]['slo_alert']).to be(true)
    expect(res[:record][:payload]['window_sha256']).to match(/\A[0-9a-f]{64}\z/)
    expect(res[:event]['specversion']).to eq('1.0')
  end

  it 'drops head sampling in degraded mode while preserving tail anomalies' do
    degraded_registry.set(tenant_a, true)
    res = service.create_window(
      tenant_id: tenant_a, actor_id: actor_id, service_name: 'chatwoot-api',
      head_sample_rate: 1.0, traces: traces
    )

    expect(res[:record][:payload]['degraded_mode']).to be(true)
    expect(res[:record][:payload]['kept_traces'].map { |t| t['trace_id'] }).to eq(%w[tr-err tr-slow tr-cost])
  end

  it 'validates inputs and enforces Idempotency-Key, optimistic locking, tenant isolation, and immutable usage' do
    expect do
      service.create_window(tenant_id: tenant_a, actor_id: actor_id, service_name: '', head_sample_rate: 0.5)
    end.to raise_error(ArgumentError, /service_name/)

    expect do
      service.create_window(tenant_id: tenant_a, actor_id: actor_id, service_name: 'api', head_sample_rate: 1.5)
    end.to raise_error(ArgumentError, /head_sample_rate/)

    first = service.create_window(
      tenant_id: tenant_a, actor_id: actor_id, service_name: 'api', idempotency_key: 'idem-k'
    )
    replay = service.create_window(
      tenant_id: tenant_a, actor_id: actor_id, service_name: 'api', idempotency_key: 'idem-k'
    )
    expect(replay[:record][:id]).to eq(first[:record][:id])

    expect do
      service.get_window(tenant_id: tenant_b, id: first[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

    updated = service.update_window(
      tenant_id: tenant_a, actor_id: actor_id, id: first[:record][:id], expected_version: 1, head_sample_rate: 0.25
    )
    expect(updated[:record][:version]).to eq(2)

    expect do
      service.update_window(
        tenant_id: tenant_a, actor_id: actor_id, id: first[:record][:id], expected_version: 1, head_sample_rate: 0.5
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)

    usage_before = service.total_usage(tenant_id: tenant_a)
    service.delete_window(tenant_id: tenant_a, id: first[:record][:id])
    expect(service.total_usage(tenant_id: tenant_a)).to eq(usage_before)
  end
end
