# frozen_string_literal: true

require 'securerandom'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/runtime_primitives'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'
require_relative '../../../../lib/chartwebprem/batch1/f03_kb_deflection'

RSpec.describe Chartwebprem::Batch1::F03KbDeflection do
  let(:secret) { 'test-signing-secret-must-be-at-least-32-bytes-long!' }
  let(:tenant_a) { 'tenant-alpha' }
  let(:tenant_b) { 'tenant-beta' }
  let(:actor_id) { 'user-101' }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: @sqlite_path) }
  let(:circuit_breaker) { Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new(failure_threshold: 5) }
  let(:service) do
    described_class.new(
      repository: repo,
      signing_secret_provider: -> { secret },
      circuit_breaker: circuit_breaker
    )
  end

  around do |example|
    Dir.mktmpdir do |dir|
      @sqlite_path = File.join(dir, 'f03_test.sqlite3')
      example.run
    end
  end

  def create_sample_article(tenant: tenant_a, title: 'Password Reset Guide',
                            body: 'Users can reset their password from Settings. Verification codes expire in 10 minutes.',
                            tags: %w[auth password], rules: ['if:reset_password'], idempotency_key: nil)
    service.create_article(
      tenant_id: tenant, actor_id: actor_id, title: title, body: body,
      tags: tags, rules: rules, node_id: 'node-a', idempotency_key: idempotency_key
    )
  end

  describe 'CRUD lifecycle and CloudEvents 1.0' do
    it 'creates, fetches, and lists articles with a valid CloudEvent envelope' do
      created = create_sample_article
      article = created[:article]
      event = created[:event]

      expect(article[:entity_key]).to eq('chartwebprem_core_f03_state_f03')
      expect(article[:version]).to eq(1)
      expect(event['specversion']).to eq('1.0')
      expect(event['type']).to eq('com.meridian.r21.r42_knowledge_base_autonomous_deflection.v1')
      expect(event['tenantid']).to eq(tenant_a)

      fetched = service.get_article(tenant_id: tenant_a, id: article[:id])
      expect(fetched[:payload]['title']).to eq('Password Reset Guide')

      listed = service.list_articles(tenant_id: tenant_a)
      expect(listed[:total]).to eq(1)
      expect(listed[:sla_p95_ms]).to eq(45)
    end

    it 'replays Idempotency-Key without creating duplicate records' do
      key = "idem-#{SecureRandom.hex(4)}"
      first = create_sample_article(idempotency_key: key)
      second = create_sample_article(idempotency_key: key)

      expect(second[:article][:id]).to eq(first[:article][:id])
      expect(service.list_articles(tenant_id: tenant_a)[:total]).to eq(1)
    end
  end

  describe 'Lamport and vector-clock delta reconciliation' do
    it 'converges deterministically when concurrent deltas arrive in opposite orders' do
      base_a = create_sample_article[:article]
      base_b = create_sample_article[:article]

      delta_x = {
        'title' => 'Reset Password vX', 'body' => 'Option X instructions.',
        'tags' => ['auth'], 'rules' => ['rule-x'],
        'lamport_clock' => 5, 'vector_clock' => { 'node-a' => 2 }
      }
      delta_y = {
        'title' => 'Reset Password vY', 'body' => 'Option Y instructions.',
        'tags' => ['auth'], 'rules' => ['rule-y'],
        'lamport_clock' => 5, 'vector_clock' => { 'node-b' => 2 }
      }

      a1 = service.reconcile_delta(tenant_id: tenant_a, actor_id: actor_id, id: base_a[:id], expected_version: 1, delta: delta_x)
      a2 = service.reconcile_delta(tenant_id: tenant_a, actor_id: actor_id, id: base_a[:id], expected_version: 2, delta: delta_y)

      b1 = service.reconcile_delta(tenant_id: tenant_a, actor_id: actor_id, id: base_b[:id], expected_version: 1, delta: delta_y)
      b2 = service.reconcile_delta(tenant_id: tenant_a, actor_id: actor_id, id: base_b[:id], expected_version: 2, delta: delta_x)

      expect(a2[:article][:payload]['snapshot_digest']).to eq(b2[:article][:payload]['snapshot_digest'])
      expect(a2[:article][:payload]['title']).to eq(b2[:article][:payload]['title'])
      expect(a2[:article][:payload]['vector_clock']).to eq('node-a' => 2, 'node-b' => 2)
      expect([a1[:merge_outcome], b1[:merge_outcome]]).to all(be_a(String))
    end

    it 'raises ConflictError (409) on stale expected_version' do
      article = create_sample_article[:article]
      service.update_article(
        tenant_id: tenant_a, actor_id: actor_id, id: article[:id],
        expected_version: 1, title: 'Updated Title'
      )

      expect do
        service.update_article(
          tenant_id: tenant_a, actor_id: actor_id, id: article[:id],
          expected_version: 1, title: 'Stale Write'
        )
      end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)
    end
  end

  describe 'snapshot compaction' do
    it 'prunes superseded deltas while preserving exact SHA-256 snapshot digest' do
      article = create_sample_article[:article]
      updated = service.update_article(
        tenant_id: tenant_a, actor_id: actor_id, id: article[:id],
        expected_version: 1, body: 'Updated body with reset instructions.'
      )[:article]
      digest_before = updated[:payload]['snapshot_digest']
      expect(updated[:payload]['deltas'].length).to eq(1)

      compacted = service.compact_snapshot(
        tenant_id: tenant_a, actor_id: actor_id, id: article[:id], expected_version: 2
      )

      expect(compacted[:pruned_deltas]).to eq(1)
      expect(compacted[:snapshot_digest]).to eq(digest_before)
      expect(compacted[:article][:payload]['deltas']).to eq([])
      expect(compacted[:article][:payload]['compacted_count']).to eq(1)
    end
  end

  describe 'autonomous query deflection' do
    it 'deflects high-confidence queries with grounded citation spans' do
      article = create_sample_article[:article]
      res = service.deflect_query(
        tenant_id: tenant_a, actor_id: actor_id,
        query: 'how to reset password verification code', min_confidence: 0.35
      )

      expect(res[:deflected]).to be(true)
      expect(res[:decision]).to eq('autonomous_deflect')
      expect(res[:article_id]).to eq(article[:id])
      expect(res[:citations]).not_to be_empty
      expect(res[:citations].first[:start_offset]).to be >= 0
    end

    it 'escalates low-confidence queries without citations' do
      create_sample_article
      res = service.deflect_query(
        tenant_id: tenant_a, actor_id: actor_id,
        query: 'enterprise billing invoice refund policy', min_confidence: 0.5
      )

      expect(res[:deflected]).to be(false)
      expect(res[:decision]).to eq('escalate_to_agent')
      expect(res[:citations]).to eq([])
    end
  end

  describe 'tenant isolation, immutable usage ledger, and resilience' do
    it 'isolates records across tenants' do
      article_a = create_sample_article(tenant: tenant_a)[:article]

      expect do
        service.get_article(tenant_id: tenant_b, id: article_a[:id])
      end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

      expect do
        service.delete_article(tenant_id: tenant_b, actor_id: actor_id, id: article_a[:id])
      end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
    end

    it 'never refunds usage ledger on delete' do
      article = create_sample_article[:article]
      usage_before = repo.total_usage(tenant_id: tenant_a, feature_id: 'R21-F03')
      expect(usage_before).to eq(1)

      deleted = service.delete_article(tenant_id: tenant_a, actor_id: actor_id, id: article[:id])
      expect(deleted[:deleted]).to be(true)
      expect(deleted[:total_usage]).to eq(usage_before)
      expect(repo.total_usage(tenant_id: tenant_a, feature_id: 'R21-F03')).to eq(usage_before)
    end

    it 'fails closed when tenant circuit breaker is open' do
      5.times { circuit_breaker.record_failure(tenant_a) }

      expect do
        service.list_articles(tenant_id: tenant_a)
      end.to raise_error(Chartwebprem::RuntimePrimitives::CircuitOpenError)
    end

    it 'rejects invalid inputs with ValidationError' do
      expect do
        service.create_article(tenant_id: tenant_a, actor_id: actor_id, title: '  ', body: 'ok')
      end.to raise_error(Chartwebprem::RuntimePrimitives::ValidationError)

      expect do
        service.deflect_query(tenant_id: tenant_a, actor_id: actor_id, query: 'password', min_confidence: 1.5)
      end.to raise_error(Chartwebprem::RuntimePrimitives::ValidationError)
    end
  end
end
