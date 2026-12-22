# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../../../../lib/chartwebprem/batch3/f14_hybrid_search'
require_relative '../../../../lib/chartwebprem/persistence/active_record_repository'

RSpec.describe Chartwebprem::Batch3::F14HybridSearch do
  let(:tmpdir) { Dir.mktmpdir('f14_hybrid_search_spec') }
  let(:sqlite_path) { File.join(tmpdir, 'f14_test.sqlite3') }
  let(:repo) { Chartwebprem::Persistence::ActiveRecordRepository.new(sqlite_path: sqlite_path) }
  let(:degraded_registry) { Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new }
  let(:service) { described_class.new(repo: repo, degraded_registry: degraded_registry) }

  let(:tenant_a) { 'tenant-alpha' }
  let(:tenant_b) { 'tenant-beta' }
  let(:actor) { 'actor-1' }

  let(:documents) do
    [
      {
        id: 'doc-lexical',
        text: 'billing invoice payment receipt troubleshooting guide',
        vector: [0.05, 0.95, 0.0]
      },
      {
        id: 'doc-semantic',
        text: 'annual revenue forecast chart quarterly growth metrics',
        vector: [0.98, 0.02, 0.0]
      },
      {
        id: 'doc-hybrid',
        text: 'billing revenue analytics dashboard report',
        vector: [0.92, 0.35, 0.0]
      }
    ]
  end

  after do
    FileUtils.rm_rf(tmpdir)
  end

  describe 'constants' do
    it 'exposes the required R21-F14 contract constants' do
      expect(described_class::FEATURE_ID).to eq('R21-F14')
      expect(described_class::ENTITY_KEY).to eq('chartwebprem_search_sync_checkpoints_f14')
      expect(described_class::EVENT_TYPE).to eq('com.meridian.r21.r24_hybrid_lexical_vector_search_adapter.v1')
      expect(described_class::CONTRACT_VERSION).to eq('contracts.search.hybrid.http.v1')
      expect(described_class::BM25_K1).to eq(1.5)
      expect(described_class::BM25_B).to eq(0.75)
      expect(described_class::RRF_K).to eq(60.0)
    end
  end

  describe '#quantize_int8' do
    it 'maps normalized floats into integer range -127..127' do
      quantized = service.quantize_int8([1.0, -1.0, 0.0, 0.5])
      expect(quantized).to all(be_a(Integer))
      expect(quantized).to all(be_between(-127, 127))
      expect(quantized[0]).to eq(-quantized[1])
      expect(quantized[2]).to eq(0)
    end

    it 'returns zeros for a zero vector' do
      expect(service.quantize_int8([0.0, 0.0, 0.0])).to eq([0, 0, 0])
    end
  end

  describe 'checkpoint CRUD, SHA-256 digest, and CloudEvent 1.0' do
    it 'creates, reads, lists, updates, and deletes a checkpoint without refunding usage' do
      created = service.create_checkpoint(
        tenant_id: tenant_a,
        actor_id: actor,
        corpus_name: 'finance-kb',
        documents: documents
      )

      expect(created[:feature_id]).to eq('R21-F14')
      expect(created[:contract_version]).to eq('contracts.search.hybrid.http.v1')
      expect(created[:latency_ms]).to be_a(Numeric)
      expect(created[:event]['specversion']).to eq('1.0')
      expect(created[:event]['type']).to eq(described_class::EVENT_TYPE)
      expect(created[:event]['tenantid']).to eq(tenant_a)

      record = created[:record]
      expect(record[:payload]['corpus_digest']).to match(/\A[0-9a-f]{64}\z/)
      expect(record[:payload]['quantization']).to eq('int8_scalar')
      expect(record[:payload]['documents'].first['quantized_vector']).to all(be_between(-127, 127))

      fetched = service.get_checkpoint(tenant_id: tenant_a, id: record[:id])
      expect(fetched[:id]).to eq(record[:id])

      listed = service.list_checkpoints(tenant_id: tenant_a)
      expect(listed.map { |r| r[:id] }).to eq([record[:id]])

      updated = service.update_checkpoint(
        tenant_id: tenant_a,
        actor_id: actor,
        id: record[:id],
        expected_version: 1,
        documents: documents.first(2)
      )
      expect(updated[:record][:version]).to eq(2)
      expect(updated[:record][:payload]['document_count']).to eq(2)
      expect(updated[:record][:payload]['corpus_digest']).not_to eq(record[:payload]['corpus_digest'])

      expect(service.total_usage(tenant_id: tenant_a)).to eq(2)

      deleted = service.delete_checkpoint(tenant_id: tenant_a, id: record[:id])
      expect(deleted[:deleted]).to be(true)
      expect(service.total_usage(tenant_id: tenant_a)).to eq(2)
    end
  end

  describe '#hybrid_search' do
    let!(:checkpoint) do
      service.create_checkpoint(
        tenant_id: tenant_a,
        actor_id: actor,
        corpus_name: 'search-corpus',
        documents: documents
      )[:record]
    end

    it 'fuses BM25 and int8-quantized cosine vector rankings via RRF to beat pure lexical on semantic match' do
      bm25_only = service.hybrid_search(
        tenant_id: tenant_a,
        checkpoint_id: checkpoint[:id],
        query: 'billing invoice',
        query_vector: nil,
        top_k: 3
      )
      expect(bm25_only[:mode]).to eq('bm25_only')
      expect(bm25_only[:results].first[:id]).to eq('doc-lexical')

      hybrid = service.hybrid_search(
        tenant_id: tenant_a,
        checkpoint_id: checkpoint[:id],
        query: 'billing',
        query_vector: [0.95, 0.25, 0.0],
        top_k: 3
      )
      expect(hybrid[:mode]).to eq('hybrid_rrf')
      expect(hybrid[:degraded_mode]).to be(false)
      expect(hybrid[:latency_ms]).to be_a(Numeric)
      expect(hybrid[:results].first[:id]).to eq('doc-hybrid')
      expect(hybrid[:results].first[:vector_score]).to be > hybrid[:results].last[:vector_score]
      expect(hybrid[:event]['specversion']).to eq('1.0')
    end

    it 'falls back deterministically to BM25-only when tenant is in degraded mode' do
      degraded_registry.set(tenant_a, true)

      result = service.hybrid_search(
        tenant_id: tenant_a,
        checkpoint_id: checkpoint[:id],
        query: 'billing invoice',
        query_vector: [1.0, 0.0, 0.0],
        top_k: 3
      )

      expect(result[:mode]).to eq('degraded_bm25_only')
      expect(result[:degraded_mode]).to be(true)
      expect(result[:results].first[:id]).to eq('doc-lexical')
      expect(result[:results]).to all(include(vector_score: 0.0))
    end
  end

  describe 'validation, idempotency, locking, and isolation' do
    it 'raises ArgumentError for empty corpus documents or empty query' do
      expect do
        service.create_checkpoint(tenant_id: tenant_a, actor_id: actor, corpus_name: 'empty', documents: [])
      end.to raise_error(ArgumentError)

      checkpoint = service.create_checkpoint(
        tenant_id: tenant_a,
        actor_id: actor,
        corpus_name: 'valid',
        documents: documents
      )[:record]

      expect do
        service.hybrid_search(tenant_id: tenant_a, checkpoint_id: checkpoint[:id], query: '   ')
      end.to raise_error(ArgumentError)
    end

    it 'replays the same checkpoint record for a repeated Idempotency-Key' do
      first = service.create_checkpoint(
        tenant_id: tenant_a,
        actor_id: actor,
        corpus_name: 'idem',
        documents: documents,
        idempotency_key: 'idem-key-123'
      )
      second = service.create_checkpoint(
        tenant_id: tenant_a,
        actor_id: actor,
        corpus_name: 'idem',
        documents: documents,
        idempotency_key: 'idem-key-123'
      )

      expect(second[:record][:id]).to eq(first[:record][:id])
    end

    it 'raises ConflictError on stale expected_version during update' do
      checkpoint = service.create_checkpoint(
        tenant_id: tenant_a,
        actor_id: actor,
        corpus_name: 'versioned',
        documents: documents
      )[:record]

      expect do
        service.update_checkpoint(
          tenant_id: tenant_a,
          actor_id: actor,
          id: checkpoint[:id],
          expected_version: 99,
          documents: documents
        )
      end.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)
    end

    it 'enforces strict cross-tenant isolation with NotFoundError' do
      checkpoint = service.create_checkpoint(
        tenant_id: tenant_a,
        actor_id: actor,
        corpus_name: 'isolated',
        documents: documents
      )[:record]

      expect do
        service.get_checkpoint(tenant_id: tenant_b, id: checkpoint[:id])
      end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

      expect do
        service.update_checkpoint(
          tenant_id: tenant_b,
          actor_id: actor,
          id: checkpoint[:id],
          expected_version: 1,
          documents: documents
        )
      end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

      expect do
        service.delete_checkpoint(tenant_id: tenant_b, id: checkpoint[:id])
      end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)

      expect do
        service.hybrid_search(tenant_id: tenant_b, checkpoint_id: checkpoint[:id], query: 'billing')
      end.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
    end
  end
end
