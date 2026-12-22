# frozen_string_literal: true

require 'json'
require 'securerandom'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch1
    # R21-F03: R42 Knowledge-Base Autonomous Deflection service.
    # Implements conflict-free delta reconciliation (Lamport + vector clocks with SHA-256 tie-break),
    # deterministic snapshot compaction, and grounded TF/token-overlap query deflection.
    class F03KbDeflection
      FEATURE_ID = 'R21-F03'
      ENTITY_KEY = 'chartwebprem_core_f03_state_f03'
      EVENT_TYPE = 'com.meridian.r21.r42_knowledge_base_autonomous_deflection.v1'
      EVENT_SOURCE = '/chartwebprem/r21/f03'
      SLA_P95_MS = 45
      DEFAULT_MIN_CONFIDENCE = 0.35
      STOP_WORDS = %w[the a an is are was were to of in for on with at by from as or and be this that it].freeze

      def initialize(repository:, signing_secret_provider:, circuit_breaker: nil, rate_limiter: nil,
                     degraded_registry: nil)
        @repo = repository
        @signing_secret_provider = signing_secret_provider
        @circuit_breaker = circuit_breaker || RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_article(tenant_id:, actor_id:, title:, body:, tags: [], rules: [], node_id: 'primary',
                         idempotency_key: nil)
        guard_tenant!(tenant_id)
        content = validated_content!(title: title, body: body, tags: tags, rules: rules)
        payload = initial_payload(content, node_id)
        record = @repo.create_state(
          tenant_id: tenant_id, feature_id: FEATURE_ID, entity_key: ENTITY_KEY,
          payload: payload, actor_id: actor_id, idempotency_key: idempotency_key
        )
        record_operation!(tenant_id, actor_id, 'create_article', record[:id], payload['snapshot_digest'])
        { article: record, event: build_event(tenant_id, record[:id], 'created', record[:version]) }
      end

      def get_article(tenant_id:, id:)
        guard_tenant!(tenant_id)
        fetch_article!(tenant_id, id)
      end

      def list_articles(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        rows = @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit.to_i)
        { articles: rows, total: rows.length, sla_p95_ms: SLA_P95_MS }
      end

      def update_article(tenant_id:, actor_id:, id:, expected_version:, **attrs)
        current = fetch_article!(tenant_id, id)
        delta = build_causal_delta(current[:payload], attrs)
        reconcile_delta(
          tenant_id: tenant_id, actor_id: actor_id, id: id,
          expected_version: expected_version, delta: delta
        )
      end

      def reconcile_delta(tenant_id:, actor_id:, id:, expected_version:, delta:)
        guard_tenant!(tenant_id)
        current = fetch_article!(tenant_id, id)
        merged, outcome = merge_payload(current[:payload], delta)
        updated = @repo.update_state(
          tenant_id: tenant_id, feature_id: FEATURE_ID, id: id,
          expected_version: expected_version, payload: merged
        )
        record_operation!(tenant_id, actor_id, 'reconcile_delta', id, merged['snapshot_digest'])
        { article: updated, merge_outcome: outcome, event: build_event(tenant_id, id, outcome, updated[:version]) }
      end

      def compact_snapshot(tenant_id:, actor_id:, id:, expected_version:)
        guard_tenant!(tenant_id)
        current = fetch_article!(tenant_id, id)
        compacted, pruned = build_compacted_payload(current[:payload])
        updated = @repo.update_state(
          tenant_id: tenant_id, feature_id: FEATURE_ID, id: id,
          expected_version: expected_version, payload: compacted
        )
        record_operation!(tenant_id, actor_id, 'compact_snapshot', id, compacted['snapshot_digest'])
        {
          article: updated, pruned_deltas: pruned, snapshot_digest: compacted['snapshot_digest'],
          event: build_event(tenant_id, id, 'compacted', updated[:version])
        }
      end

      def deflect_query(tenant_id:, actor_id:, query:, min_confidence: DEFAULT_MIN_CONFIDENCE, limit: 50)
        guard_tenant!(tenant_id)
        q_tokens = tokenize_query!(query)
        threshold = validated_threshold!(min_confidence)
        articles = @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit.to_i)
        best = score_articles(articles, q_tokens).max_by { |c| [c[:score], c[:article_id]] }
        result = build_deflection_result(best, threshold)
        record_operation!(tenant_id, actor_id, 'deflect_query', best&.dig(:article_id).to_s, result[:decision])
        result.merge(event: build_event(tenant_id, result[:decision], 'deflected', 1))
      end

      def delete_article(tenant_id:, actor_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise RuntimePrimitives::NotFoundError, "Article #{id} not found" unless deleted

        append_audit!(tenant_id, actor_id, 'delete_article', { article_id: id.to_s, usage_refunded: false })
        {
          deleted: true, id: id.to_s,
          total_usage: @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID),
          event: build_event(tenant_id, id, 'deleted', 0)
        }
      end

      private

      def guard_tenant!(tenant_id)
        key = tenant_id.to_s
        raise RuntimePrimitives::ValidationError, 'tenant_id is required' if key.strip.empty?
        raise RuntimePrimitives::CircuitOpenError, "Circuit open for tenant #{key}" if @circuit_breaker.open?(key)
        raise RuntimePrimitives::RateLimitError, "Rate limit exceeded for tenant #{key}" unless @rate_limiter.allow?(key)
        raise RuntimePrimitives::CircuitOpenError, "Tenant #{key} in degraded mode" if @degraded_registry.degraded?(key)
      end

      def fetch_article!(tenant_id, id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise RuntimePrimitives::NotFoundError, "Article #{id} not found" unless record

        record
      end

      def validated_content!(title:, body:, tags:, rules:)
        t = title.to_s.strip
        b = body.to_s.strip
        raise RuntimePrimitives::ValidationError, 'title and body are required' if t.empty? || b.empty?

        {
          'title' => t,
          'body' => b,
          'tags' => Array(tags).map { |x| x.to_s.strip.downcase }.reject(&:empty?).uniq.sort,
          'rules' => Array(rules).map { |x| x.to_s.strip }.reject(&:empty?).uniq.sort
        }
      end

      def initial_payload(content, node_id)
        node = node_id.to_s.strip.empty? ? 'primary' : node_id.to_s
        digest = content_digest(content)
        content.merge(
          'lamport_clock' => 1,
          'winner_lamport' => 1,
          'vector_clock' => { node => 1 },
          'snapshot_digest' => digest,
          'deltas' => [],
          'compacted_count' => 0
        )
      end

      def build_causal_delta(payload, attrs)
        node = (attrs[:node_id] || 'primary').to_s
        cur_vc = payload['vector_clock'] || {}
        next_vc = attrs[:vector_clock] || cur_vc.merge(node => cur_vc.fetch(node, 0).to_i + 1)
        {
          'title' => attrs.key?(:title) ? attrs[:title] : payload['title'],
          'body' => attrs.key?(:body) ? attrs[:body] : payload['body'],
          'tags' => attrs.key?(:tags) ? attrs[:tags] : payload['tags'],
          'rules' => attrs.key?(:rules) ? attrs[:rules] : payload['rules'],
          'node_id' => node,
          'lamport_clock' => attrs[:lamport_clock] || (payload['lamport_clock'].to_i + 1),
          'vector_clock' => next_vc
        }
      end

      def merge_payload(current, raw_delta)
        incoming = normalize_delta(current, raw_delta)
        outcome = resolve_winner(current, incoming)
        retain = outcome == 'current_retained'
        winner = retain ? extract_content(current) : extract_content(incoming)
        win_lamport = retain ? current.fetch('winner_lamport', current['lamport_clock']).to_i : incoming['lamport_clock']
        merged_vc = merge_vector_clocks(current['vector_clock'] || {}, incoming['vector_clock'])
        merged_lamport = [current['lamport_clock'].to_i, incoming['lamport_clock']].max + 1
        deltas = append_delta(current['deltas'], incoming)
        [winner.merge(
          'lamport_clock' => merged_lamport, 'winner_lamport' => win_lamport,
          'vector_clock' => merged_vc, 'snapshot_digest' => content_digest(winner),
          'deltas' => deltas, 'compacted_count' => current['compacted_count'].to_i
        ), outcome]
      end

      def append_delta(existing, incoming)
        entry = {
          'id' => incoming['delta_id'],
          'digest' => incoming['digest'],
          'lamport' => incoming['lamport_clock']
        }
        (Array(existing) + [entry]).uniq { |d| d['id'] }.sort_by { |d| [d['lamport'], d['digest']] }
      end

      def normalize_delta(current, raw)
        d = raw.transform_keys(&:to_s)
        content = validated_content!(
          title: d.fetch('title', current['title']),
          body: d.fetch('body', current['body']),
          tags: d.fetch('tags', current['tags']),
          rules: d.fetch('rules', current['rules'])
        )
        vc = (d['vector_clock'] || {}).transform_keys(&:to_s).transform_values(&:to_i)
        digest = content_digest(content)
        content.merge(
          'lamport_clock' => d.fetch('lamport_clock', current['lamport_clock'].to_i + 1).to_i,
          'vector_clock' => vc,
          'digest' => digest,
          'delta_id' => (d['delta_id'] || digest[0, 16]).to_s
        )
      end

      def resolve_winner(current, incoming)
        vc_cmp = compare_vector_clocks(current['vector_clock'] || {}, incoming['vector_clock'])
        return 'incoming_applied' if vc_cmp == :incoming_dominates
        return 'current_retained' if vc_cmp == :current_dominates

        cur_lamport = current.fetch('winner_lamport', current['lamport_clock']).to_i
        cur_pair = [cur_lamport, content_digest(extract_content(current))]
        inc_pair = [incoming['lamport_clock'], incoming['digest']]
        (inc_pair <=> cur_pair) >= 0 ? 'concurrent_incoming_won' : 'current_retained'
      end

      def compare_vector_clocks(cur_vc, inc_vc)
        keys = (cur_vc.keys | inc_vc.keys)
        cur_ahead = keys.any? { |k| cur_vc.fetch(k, 0).to_i > inc_vc.fetch(k, 0).to_i }
        inc_ahead = keys.any? { |k| inc_vc.fetch(k, 0).to_i > cur_vc.fetch(k, 0).to_i }
        return :incoming_dominates if inc_ahead && !cur_ahead
        return :current_dominates if cur_ahead && !inc_ahead

        :concurrent
      end

      def merge_vector_clocks(cur_vc, inc_vc)
        (cur_vc.keys | inc_vc.keys).sort.each_with_object({}) do |k, out|
          out[k] = [cur_vc.fetch(k, 0).to_i, inc_vc.fetch(k, 0).to_i].max
        end
      end

      def build_compacted_payload(payload)
        digest = content_digest(extract_content(payload))
        existing_digest = payload['snapshot_digest'].to_s
        raise RuntimePrimitives::ConflictError, 'Snapshot digest mismatch before compaction' if !existing_digest.empty? && existing_digest != digest

        pruned = Array(payload['deltas']).length
        compacted = payload.merge(
          'deltas' => [],
          'snapshot_digest' => digest,
          'compacted_count' => payload['compacted_count'].to_i + pruned
        )
        [compacted, pruned]
      end

      def extract_content(hash)
        {
          'title' => hash['title'].to_s,
          'body' => hash['body'].to_s,
          'tags' => Array(hash['tags']).sort,
          'rules' => Array(hash['rules']).sort
        }
      end

      def content_digest(content)
        RuntimePrimitives.sha256_hex(JSON.generate(extract_content(content)))
      end

      def tokenize_query!(query)
        tokens = tokenize(query.to_s).uniq
        raise RuntimePrimitives::ValidationError, 'query must contain searchable terms' if tokens.empty?

        tokens
      end

      def tokenize(text)
        text.downcase.scan(/[a-z0-9]+/).reject { |t| t.length < 2 || STOP_WORDS.include?(t) }
      end

      def validated_threshold!(value)
        num = Float(value)
        raise RuntimePrimitives::ValidationError, 'min_confidence must be between 0.0 and 1.0' unless (0.0..1.0).cover?(num)

        num
      rescue ArgumentError, TypeError
        raise RuntimePrimitives::ValidationError, 'min_confidence must be a valid number'
      end

      def score_articles(articles, q_tokens)
        articles.map do |article|
          p = article[:payload]
          raw = field_overlap_score(p, q_tokens)
          score = [raw, 1.0].min.round(4)
          spans = extract_citation_spans(article[:id], p, q_tokens)
          { article_id: article[:id], title: p['title'], score: score, citations: spans }
        end
      end

      def field_overlap_score(payload, q_tokens)
        t_hits = (tokenize(payload['title'].to_s).uniq & q_tokens).length * 2.0
        b_tokens = tokenize(payload['body'].to_s)
        b_hits = (b_tokens.uniq & q_tokens).length * 1.0
        tf_bonus = q_tokens.sum { |tok| [b_tokens.count(tok) - 1, 0].max } * 0.1
        meta_text = "#{Array(payload['tags']).join(' ')} #{Array(payload['rules']).join(' ')}"
        meta_hits = (tokenize(meta_text).uniq & q_tokens).length * 1.5
        (t_hits + b_hits + meta_hits + tf_bonus) / (q_tokens.length * 2.5)
      end

      def extract_citation_spans(article_id, payload, q_tokens)
        body = payload['body'].to_s
        spans = []
        offset = 0
        body.split(/(?<=[.!?])\s+/).each do |sentence|
          idx = body.index(sentence, offset) || offset
          offset = idx + sentence.length
          hits = (tokenize(sentence).uniq & q_tokens).length
          next if hits.zero?

          spans << {
            article_id: article_id, title: payload['title'], span: sentence.strip,
            start_offset: idx, end_offset: offset, hits: hits
          }
        end
        spans.sort_by { |s| [-s[:hits], s[:start_offset]] }.first(3)
      end

      def build_deflection_result(best, threshold)
        if best && best[:score] >= threshold
          {
            deflected: true, decision: 'autonomous_deflect', confidence: best[:score],
            min_confidence: threshold, article_id: best[:article_id],
            citations: best[:citations], answer_excerpt: best[:citations].first&.dig(:span)
          }
        else
          {
            deflected: false, decision: 'escalate_to_agent', confidence: best ? best[:score] : 0.0,
            min_confidence: threshold, article_id: nil, citations: [], answer_excerpt: nil
          }
        end
      end

      def record_operation!(tenant_id, actor_id, operation, subject_id, digest)
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: operation)
        append_audit!(tenant_id, actor_id, operation, { subject_id: subject_id.to_s, digest: digest.to_s })
        @circuit_breaker.record_success(tenant_id)
      end

      def append_audit!(tenant_id, actor_id, action, payload)
        @repo.append_audit(
          tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id,
          action: action, payload: payload, signing_secret: @signing_secret_provider.call.to_s
        )
      end

      def build_event(tenant_id, subject, action, version)
        RuntimePrimitives.cloud_event(
          type: EVENT_TYPE, source: EVENT_SOURCE, subject: subject, tenant_id: tenant_id,
          data: { feature_id: FEATURE_ID, action: action, version: version, entity_key: ENTITY_KEY }
        )
      end
    end
  end
end
