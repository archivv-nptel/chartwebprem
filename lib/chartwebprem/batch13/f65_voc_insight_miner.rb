# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch13
    # R21-F65: Voice-of-Customer (VoC) Bug & Feature-Request Miner
    # Mines anonymized customer feedback into categorized product insights, scrubs PII emails,
    # computes ARR-weighted priority scores, and degrades gracefully to canonical tag clustering.
    class F65VocInsightMiner
      FEATURE_ID = 'R21-F65'
      ENTITY_KEY = 'chartwebprem_voc_insights_f65'
      EVENT_TYPE = 'com.meridian.r21.voice_of_customer_voc_bug_feature_request_miner.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      TAXONOMY_CATEGORIES = %w[bug feature_request ux_friction pricing].freeze
      EMAIL_REGEX = /\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b/

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_insight(tenant_id:, actor_id:, canonical_theme:, category:, raw_quote:,
                         linked_arr_usd:, mention_count: 1, idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_insight_payload(
            tenant_id: tenant_id,
            canonical_theme: canonical_theme,
            category: category,
            raw_quote: raw_quote,
            linked_arr_usd: linked_arr_usd,
            mention_count: mention_count
          )
        end

        record = @repo.create_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          entity_key: ENTITY_KEY,
          payload: payload,
          actor_id: actor_id,
          idempotency_key: idempotency_key
        )
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_insight')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_insight(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "VoC insight #{id} not found" unless record

        record
      end

      def list_insights(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_insight(tenant_id:, actor_id:, id:, expected_version:, canonical_theme: nil, category: nil,
                         raw_quote: nil, linked_arr_usd: nil, mention_count: nil)
        guard_tenant!(tenant_id)
        existing = get_insight(tenant_id: tenant_id, id: id)
        p = existing[:payload]
        updated_payload = build_insight_payload(
          tenant_id: tenant_id,
          canonical_theme: canonical_theme.nil? ? p['canonical_theme'] : canonical_theme,
          category: category.nil? ? p['category'] : category,
          raw_quote: raw_quote.nil? ? p['anonymized_quote'] : raw_quote,
          linked_arr_usd: linked_arr_usd.nil? ? p['linked_arr_usd'] : linked_arr_usd,
          mention_count: mention_count.nil? ? p['mention_count'] : mention_count
        )

        updated, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          @repo.update_state(
            tenant_id: tenant_id,
            feature_id: FEATURE_ID,
            id: id,
            expected_version: expected_version,
            payload: updated_payload
          )
        end
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_insight')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_insight(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "VoC insight #{id} not found" unless deleted

        { deleted: true, id: id.to_s, feature_id: FEATURE_ID }
      end

      def total_usage(tenant_id:)
        @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
      end

      private

      def guard_tenant!(tenant_id)
        raise Chartwebprem::RuntimePrimitives::RateLimitError, 'Rate limit exceeded' unless @rate_limiter.allow?(tenant_id)
        raise Chartwebprem::RuntimePrimitives::CircuitOpenError, 'Circuit breaker open' if @circuit_breaker.open?(tenant_id)
      end

      def build_insight_payload(tenant_id:, canonical_theme:, category:, raw_quote:, linked_arr_usd:, mention_count:)
        theme = canonical_theme.to_s.strip
        raise ArgumentError, 'canonical_theme is required' if theme.empty?

        cat = category.to_s.strip
        raise ArgumentError, "Unsupported category: #{category}" unless TAXONOMY_CATEGORIES.include?(cat)

        quote = raw_quote.to_s.strip
        raise ArgumentError, 'raw_quote is required' if quote.empty?

        raise ArgumentError, 'linked_arr_usd must be a non-negative Numeric' unless linked_arr_usd.is_a?(Numeric) && linked_arr_usd >= 0
        raise ArgumentError, 'mention_count must be an Integer >= 1' unless mention_count.is_a?(Integer) && mention_count >= 1

        anonymized_quote = quote.gsub(EMAIL_REGEX, '[REDACTED_EMAIL]')
        arr_priority_score = (linked_arr_usd.to_f / 1000.0 * mention_count).round(2)
        degraded = @degraded_registry.degraded?(tenant_id)

        {
          'contract_version' => CONTRACT_VERSION,
          'canonical_theme' => theme,
          'category' => cat,
          'anonymized_quote' => anonymized_quote,
          'linked_arr_usd' => linked_arr_usd.to_f,
          'mention_count' => mention_count,
          'arr_priority_score' => arr_priority_score,
          'clustering_mode' => degraded ? 'canonical_tag_only' : 'r24_semantic_cluster',
          'degraded_mode' => degraded
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/voc-insight-miner',
          subject: record[:id],
          tenant_id: record[:tenant_id],
          data: { action: action, version: record[:version], entity_key: ENTITY_KEY }
        )
        {
          feature_id: FEATURE_ID,
          entity_key: ENTITY_KEY,
          record: record,
          event: event,
          latency_ms: latency_ms
        }
      end
    end
  end
end
