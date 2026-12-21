# frozen_string_literal: true

require 'json'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch3
    # R21-F14: R24 Hybrid Lexical-Vector Search Adapter
    # Persists corpus sync checkpoints with SHA-256 digests and int8 scalar-quantized
    # embeddings, fuses BM25 lexical and quantized cosine vector rankings via
    # Reciprocal Rank Fusion (RRF), and degrades deterministically to BM25-only search.
    class F14HybridSearch
      FEATURE_ID = 'R21-F14'
      ENTITY_KEY = 'chartwebprem_search_sync_checkpoints_f14'
      EVENT_TYPE = 'com.meridian.r21.r24_hybrid_lexical_vector_search_adapter.v1'
      CONTRACT_VERSION = 'contracts.search.hybrid.http.v1'
      BM25_K1 = 1.5
      BM25_B = 0.75
      RRF_K = 60.0

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_checkpoint(tenant_id:, actor_id:, corpus_name:, documents:, idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_checkpoint_payload(corpus_name: corpus_name, documents: documents)
        end

        record = @repo.create_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          entity_key: ENTITY_KEY,
          payload: payload,
          actor_id: actor_id,
          idempotency_key: idempotency_key
        )
        @repo.record_usage(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          actor_id: actor_id,
          units: 1,
          operation: 'create_checkpoint'
        )
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_checkpoint(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Search checkpoint #{id} not found" unless record

        record
      end

      def list_checkpoints(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_checkpoint(tenant_id:, actor_id:, id:, expected_version:, documents:, corpus_name: nil, status: 'active')
        guard_tenant!(tenant_id)
        existing = get_checkpoint(tenant_id: tenant_id, id: id)
        effective_name = corpus_name || existing[:payload]['corpus_name']

        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_checkpoint_payload(corpus_name: effective_name, documents: documents)
        end

        updated = @repo.update_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          id: id,
          expected_version: expected_version,
          payload: payload,
          status: status
        )
        @repo.record_usage(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          actor_id: actor_id,
          units: 1,
          operation: 'update_checkpoint'
        )
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_checkpoint(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Search checkpoint #{id} not found" unless deleted

        { deleted: true, id: id.to_s, feature_id: FEATURE_ID }
      end

      def hybrid_search(tenant_id:, checkpoint_id:, query:, query_vector: nil, top_k: 5)
        guard_tenant!(tenant_id)
        clean_query = query.to_s.strip
        raise ArgumentError, 'query is required' if clean_query.empty?

        limit = top_k.to_i
        raise ArgumentError, 'top_k must be positive' unless limit.positive?

        checkpoint = get_checkpoint(tenant_id: tenant_id, id: checkpoint_id)
        docs = Array(checkpoint[:payload]['documents'])
        degraded = @degraded_registry.degraded?(tenant_id)

        search_output, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          execute_search(docs: docs, query: clean_query, query_vector: query_vector, top_k: limit, degraded: degraded)
        end

        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/hybrid-search',
          subject: checkpoint_id.to_s,
          tenant_id: tenant_id,
          data: {
            action: 'query',
            contract_version: CONTRACT_VERSION,
            mode: search_output[:mode],
            degraded_mode: degraded,
            result_count: search_output[:results].length,
            entity_key: ENTITY_KEY
          }
        )

        {
          feature_id: FEATURE_ID,
          entity_key: ENTITY_KEY,
          contract_version: CONTRACT_VERSION,
          checkpoint_id: checkpoint_id.to_s,
          query: clean_query,
          mode: search_output[:mode],
          degraded_mode: degraded,
          results: search_output[:results],
          event: event,
          latency_ms: latency_ms
        }
      end

      def quantize_int8(vector)
        floats = Array(vector).map(&:to_f)
        raise ArgumentError, 'vector cannot be empty' if floats.empty?

        norm = Math.sqrt(floats.sum { |val| val * val })
        return Array.new(floats.length, 0) if norm.zero?

        floats.map do |val|
          scaled = ((val / norm) * 127.0).round
          scaled.clamp(-127, 127)
        end
      end

      def total_usage(tenant_id:)
        @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
      end

      private

      def guard_tenant!(tenant_id)
        raise Chartwebprem::RuntimePrimitives::RateLimitError, 'Rate limit exceeded' unless @rate_limiter.allow?(tenant_id)
        raise Chartwebprem::RuntimePrimitives::CircuitOpenError, 'Circuit breaker open' if @circuit_breaker.open?(tenant_id)
      end

      def build_checkpoint_payload(corpus_name:, documents:)
        clean_name = corpus_name.to_s.strip
        raise ArgumentError, 'corpus_name is required' if clean_name.empty?

        raw_docs = Array(documents)
        raise ArgumentError, 'documents cannot be empty' if raw_docs.empty?

        normalized_docs = raw_docs.map { |doc| normalize_document(doc) }
        digest_input = {
          'corpus_name' => clean_name,
          'documents' => normalized_docs.sort_by { |d| d['id'] }
        }
        corpus_digest = Chartwebprem::RuntimePrimitives.sha256_hex(JSON.generate(digest_input))

        {
          'contract_version' => CONTRACT_VERSION,
          'corpus_name' => clean_name,
          'document_count' => normalized_docs.length,
          'quantization' => 'int8_scalar',
          'corpus_digest' => corpus_digest,
          'documents' => normalized_docs
        }
      end

      def normalize_document(doc)
        hash = doc.transform_keys(&:to_s)
        doc_id = hash['id'].to_s.strip
        text = hash['text'].to_s.strip
        raise ArgumentError, 'document id is required' if doc_id.empty?
        raise ArgumentError, 'document text is required' if text.empty?

        entry = {
          'id' => doc_id,
          'text' => text,
          'metadata' => hash['metadata'].is_a?(Hash) ? hash['metadata'].transform_keys(&:to_s) : {}
        }
        if hash.key?('vector') && !hash['vector'].nil?
          entry['quantized_vector'] = quantize_int8(hash['vector'])
        end
        entry
      end

      def execute_search(docs:, query:, query_vector:, top_k:, degraded:)
        bm25_scores = compute_bm25_scores(docs, query)
        has_vectors = docs.any? { |d| d['quantized_vector'].is_a?(Array) && !d['quantized_vector'].empty? }
        use_hybrid = !degraded && !query_vector.nil? && !Array(query_vector).empty? && has_vectors

        if use_hybrid
          ranked = fuse_hybrid_rrf(docs: docs, bm25_scores: bm25_scores, query_vector: query_vector, top_k: top_k)
          { mode: 'hybrid_rrf', results: ranked }
        else
          ranked = rank_bm25_only(docs: docs, bm25_scores: bm25_scores, top_k: top_k)
          mode = degraded ? 'degraded_bm25_only' : 'bm25_only'
          { mode: mode, results: ranked }
        end
      end

      def compute_bm25_scores(docs, query)
        query_terms = tokenize(query)
        return docs.each_with_object({}) { |d, h| h[d['id']] = 0.0 } if docs.empty? || query_terms.empty?

        doc_tokens = docs.map { |d| [d['id'], tokenize(d['text'])] }.to_h
        avgdl = doc_tokens.values.sum(&:length).to_f / docs.length
        avgdl = 1.0 if avgdl.zero?

        df_map = query_terms.uniq.each_with_object({}) do |term, counts|
          counts[term] = doc_tokens.values.count { |tokens| tokens.include?(term) }
        end

        num_docs = docs.length.to_f
        docs.each_with_object({}) do |doc, scores|
          tokens = doc_tokens[doc['id']]
          dl = tokens.length.to_f
          tf_map = tokens.tally

          scores[doc['id']] = query_terms.sum do |term|
            tf = tf_map.fetch(term, 0).to_f
            next 0.0 if tf.zero?

            df = df_map.fetch(term, 0).to_f
            idf = Math.log(((num_docs - df + 0.5) / (df + 0.5)) + 1.0)
            denom = tf + (BM25_K1 * (1.0 - BM25_B + (BM25_B * (dl / avgdl))))
            idf * ((tf * (BM25_K1 + 1.0)) / denom)
          end
        end
      end

      def fuse_hybrid_rrf(docs:, bm25_scores:, query_vector:, top_k:)
        q_vec = quantize_int8(query_vector)
        vec_scores = docs.each_with_object({}) do |doc, scores|
          d_vec = doc['quantized_vector']
          scores[doc['id']] = d_vec ? quantized_cosine(q_vec, d_vec) : 0.0
        end

        by_bm25 = docs.sort_by { |d| [-bm25_scores[d['id']], d['id']] }
        by_vec = docs.sort_by { |d| [-vec_scores[d['id']], d['id']] }

        rrf_scores = Hash.new(0.0)
        by_bm25.each_with_index { |d, idx| rrf_scores[d['id']] += 1.0 / (RRF_K + idx + 1) }
        by_vec.each_with_index { |d, idx| rrf_scores[d['id']] += 1.0 / (RRF_K + idx + 1) }

        docs.map do |doc|
          id = doc['id']
          {
            id: id,
            text: doc['text'],
            metadata: doc['metadata'],
            bm25_score: bm25_scores[id].round(6),
            vector_score: vec_scores[id].round(6),
            rrf_score: rrf_scores[id].round(6)
          }
        end.sort_by { |r| [-r[:rrf_score], r[:id]] }.first(top_k)
      end

      def rank_bm25_only(docs:, bm25_scores:, top_k:)
        sorted = docs.sort_by { |d| [-bm25_scores[d['id']], d['id']] }
        sorted.each_with_index.map do |doc, idx|
          id = doc['id']
          {
            id: id,
            text: doc['text'],
            metadata: doc['metadata'],
            bm25_score: bm25_scores[id].round(6),
            vector_score: 0.0,
            rrf_score: (1.0 / (RRF_K + idx + 1)).round(6)
          }
        end.first(top_k)
      end

      def quantized_cosine(vec_a, vec_b)
        if vec_a.length != vec_b.length
          raise ArgumentError, "Vector dimension mismatch: expected #{vec_b.length}, got #{vec_a.length}"
        end

        dot = 0.0
        norm_a = 0.0
        norm_b = 0.0
        vec_a.length.times do |idx|
          a = vec_a[idx].to_f
          b = vec_b[idx].to_f
          dot += a * b
          norm_a += a * a
          norm_b += b * b
        end

        denom = Math.sqrt(norm_a) * Math.sqrt(norm_b)
        return 0.0 if denom.zero?

        dot / denom
      end

      def tokenize(text)
        text.to_s.downcase.scan(/[a-z0-9]+/)
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/hybrid-search',
          subject: record[:id],
          tenant_id: record[:tenant_id],
          data: {
            action: action,
            contract_version: CONTRACT_VERSION,
            version: record[:version],
            entity_key: ENTITY_KEY
          }
        )
        {
          feature_id: FEATURE_ID,
          entity_key: ENTITY_KEY,
          contract_version: CONTRACT_VERSION,
          record: record,
          event: event,
          latency_ms: latency_ms
        }
      end
    end
  end
end
