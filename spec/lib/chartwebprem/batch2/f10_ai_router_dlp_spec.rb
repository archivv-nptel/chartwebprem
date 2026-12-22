# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/runtime_primitives'
require_relative '../../../../lib/chartwebprem/batch2/f10_ai_router_dlp'

RSpec.describe Chartwebprem::Batch2::F10AiRouterDlp do
  let(:tmpdir) { Dir.mktmpdir('f10_ai_router_dlp_spec') }
  let(:sqlite_path) { File.join(tmpdir, 'test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: sqlite_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  let(:tenant_a) { 'tenant-alpha' }
  let(:tenant_b) { 'tenant-beta' }
  let(:actor_id) { 'user-101' }

  let(:sample_candidates) do
    [
      { id: 'fast-cheap', cost_per_1k: 0.2, latency_ms: 80, quality_score: 0.72 },
      { id: 'balanced-pro', cost_per_1k: 1.0, latency_ms: 150, quality_score: 0.91 },
      { id: 'dominated-slow', cost_per_1k: 1.5, latency_ms: 250, quality_score: 0.85 },
      { id: 'ultra-expensive', cost_per_1k: 8.0, latency_ms: 600, quality_score: 0.95 }
    ]
  end

  after do
    FileUtils.remove_entry(tmpdir) if tmpdir && Dir.exist?(tmpdir)
  end

  it 'performs full CRUD on AI routing policies with CloudEvents 1.0 envelopes' do
    created = service.create_route_policy(
      tenant_id: tenant_a,
      actor_id: actor_id,
      name: 'Primary Router',
      candidates: sample_candidates,
      max_cost_per_1k: 2.0,
      max_latency_ms: 300,
      min_quality: 0.7,
      dlp_mode: 'redact'
    )

    expect(created[:feature_id]).to eq('R21-F10')
    expect(created[:entity_key]).to eq('chartwebprem_ai_routing_traces_f10')
    expect(created[:contract_version]).to eq('contracts.ai.router.openai.v1')
    expect(created[:event]['specversion']).to eq('1.0')
    expect(created[:event]['type']).to eq('com.meridian.r21.r38_unified_ai_router_dlp_guardrails.v1')
    expect(created[:event]['tenantid']).to eq(tenant_a)
    expect(created[:latency_ms]).to be >= 0

    policy_id = created[:record][:id]
    fetched = service.get_route_policy(tenant_id: tenant_a, id: policy_id)
    expect(fetched[:payload]['name']).to eq('Primary Router')

    listed = service.list_route_policies(tenant_id: tenant_a)
    expect(listed.map { |r| r[:id] }).to include(policy_id)

    updated = service.update_route_policy(
      tenant_id: tenant_a,
      actor_id: actor_id,
      id: policy_id,
      expected_version: 1,
      name: 'Primary Router v2',
      candidates: sample_candidates,
      max_cost_per_1k: 3.0,
      max_latency_ms: 350,
      min_quality: 0.7,
      dlp_mode: 'block'
    )
    expect(updated[:record][:version]).to eq(2)
    expect(updated[:record][:payload]['name']).to eq('Primary Router v2')

    deleted = service.delete_route_policy(tenant_id: tenant_a, id: policy_id)
    expect(deleted[:deleted]).to be true
    expect { service.get_route_policy(tenant_id: tenant_a, id: policy_id) }
      .to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
  end

  it 'eliminates dominated models via Pareto frontier and respects budget/latency constraints' do
    res = service.route_request(
      tenant_id: tenant_a,
      actor_id: actor_id,
      prompt: 'Summarize quarterly churn drivers.',
      candidates: sample_candidates,
      max_cost_per_1k: 2.0,
      max_latency_ms: 300,
      min_quality: 0.7
    )

    payload = res[:record][:payload]
    frontier_ids = payload['pareto_frontier'].map { |m| m['id'] }
    eliminated_ids = payload['eliminated_models'].map { |m| m['id'] }

    expect(frontier_ids).to contain_exactly('fast-cheap', 'balanced-pro')
    expect(eliminated_ids).to contain_exactly('dominated-slow')
    expect(payload['selected_model']['id']).to eq('balanced-pro')
    expect(payload['router_overhead_ms']).to be >= 0
  end

  it 'redacts SSN, Luhn-valid credit card, email, and API keys with SHA-256 fingerprints' do
    ssn = '123-45-6789'
    card = '4532015112830366'
    email = 'alice@example.com'
    api_key = 'sk-proj1234567890abcdef'
    prompt = "SSN #{ssn}, card #{card}, email #{email}, key #{api_key}"

    res = service.route_request(
      tenant_id: tenant_a,
      actor_id: actor_id,
      prompt: prompt,
      candidates: sample_candidates,
      dlp_mode: 'redact'
    )

    sanitized = res[:record][:payload]['sanitized_prompt']
    expect(sanitized).not_to include(ssn)
    expect(sanitized).not_to include(card)
    expect(sanitized).not_to include(email)
    expect(sanitized).not_to include(api_key)

    ssn_fp = Chartwebprem::RuntimePrimitives.sha256_hex(ssn)[0, 12]
    card_fp = Chartwebprem::RuntimePrimitives.sha256_hex(card)[0, 12]
    key_fp = Chartwebprem::RuntimePrimitives.sha256_hex(api_key)[0, 12]

    expect(sanitized).to include("[REDACTED:SSN:#{ssn_fp}]")
    expect(sanitized).to include("[REDACTED:CREDIT_CARD:#{card_fp}]")
    expect(sanitized).to include("[REDACTED:API_KEY:#{key_fp}]")
  end

  it 'blocks sensitive payloads with ValidationError when dlp_mode is block' do
    expect do
      service.route_request(
        tenant_id: tenant_a,
        actor_id: actor_id,
        prompt: 'Leak key ghp_1234567890abcdef1234567890',
        candidates: sample_candidates,
        dlp_mode: 'block'
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ValidationError, /DLP blocked/)
  end

  it 'falls back deterministically to the lowest-latency compliant model in degraded mode' do
    degraded_registry.set(tenant_a, true)

    res = service.route_request(
      tenant_id: tenant_a,
      actor_id: actor_id,
      prompt: 'Health check prompt',
      candidates: sample_candidates,
      max_cost_per_1k: 2.0,
      max_latency_ms: 300,
      min_quality: 0.7
    )

    expect(res[:record][:payload]['degraded_mode']).to be true
    expect(res[:record][:payload]['selected_model']['id']).to eq('fast-cheap')
  end

  it 'replays idempotent requests using Idempotency-Key' do
    first = service.create_route_policy(
      tenant_id: tenant_a,
      actor_id: actor_id,
      name: 'Idempotent Policy',
      candidates: sample_candidates,
      idempotency_key: 'idem-f10-001'
    )
    second = service.create_route_policy(
      tenant_id: tenant_a,
      actor_id: actor_id,
      name: 'Idempotent Policy',
      candidates: sample_candidates,
      idempotency_key: 'idem-f10-001'
    )

    expect(second[:record][:id]).to eq(first[:record][:id])
  end

  it 'raises ConflictError on optimistic locking version mismatch' do
    created = service.create_route_policy(
      tenant_id: tenant_a,
      actor_id: actor_id,
      name: 'Versioned Policy',
      candidates: sample_candidates
    )

    expect do
      service.update_route_policy(
        tenant_id: tenant_a,
        actor_id: actor_id,
        id: created[:record][:id],
        expected_version: 99,
        name: 'Stale Update',
        candidates: sample_candidates
      )
    end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)
  end

  it 'enforces cross-tenant isolation with NotFoundError' do
    created = service.create_route_policy(
      tenant_id: tenant_a,
      actor_id: actor_id,
      name: 'Tenant A Secret Policy',
      candidates: sample_candidates
    )

    expect do
      service.get_route_policy(tenant_id: tenant_b, id: created[:record][:id])
    end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
  end

  it 'never refunds immutable usage ledger when deleting a policy' do
    created = service.create_route_policy(
      tenant_id: tenant_a,
      actor_id: actor_id,
      name: 'Billable Policy',
      candidates: sample_candidates
    )
    usage_before = service.total_usage(tenant_id: tenant_a)
    expect(usage_before).to be >= 1

    service.delete_route_policy(tenant_id: tenant_a, id: created[:record][:id])
    expect(service.total_usage(tenant_id: tenant_a)).to eq(usage_before)
  end
end
