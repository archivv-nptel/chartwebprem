# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch14
    # R21-F67: Self-Healing Help Center & Knowledge-Gap Auto-Drafter
    # Auto-drafts KB articles from resolved ticket clusters with a human-in-the-loop publish gate.
    class F67KnowledgeGapDrafter
      FEATURE_ID = 'R21-F67'
      ENTITY_KEY = 'chartwebprem_kb_drafts_f67'
      EVENT_TYPE = 'com.meridian.r21.self_healing_help_center_knowledge_gap_auto_drafter.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      REVIEW_EXPIRY_DAYS = 90

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_draft(tenant_id:, actor_id:, gap_cluster_key:, article_title:, draft_markdown:,
                       human_approved: false, resolved_ticket_count: 1, idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_draft_payload(
            tenant_id: tenant_id,
            gap_cluster_key: gap_cluster_key,
            article_title: article_title,
            draft_markdown: draft_markdown,
            human_approved: human_approved,
            resolved_ticket_count: resolved_ticket_count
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_draft')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_draft(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Knowledge-gap draft #{id} not found" unless record

        record
      end

      def list_drafts(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_draft(tenant_id:, actor_id:, id:, expected_version:, article_title: nil,
                       draft_markdown: nil, human_approved: nil, resolved_ticket_count: nil)
        guard_tenant!(tenant_id)
        existing = get_draft(tenant_id: tenant_id, id: id)
        p = existing[:payload]
        updated_payload = build_draft_payload(
          tenant_id: tenant_id,
          gap_cluster_key: p['gap_cluster_key'],
          article_title: article_title.nil? ? p['article_title'] : article_title,
          draft_markdown: draft_markdown.nil? ? p['draft_markdown'] : draft_markdown,
          human_approved: human_approved.nil? ? p['human_approved'] : human_approved,
          resolved_ticket_count: resolved_ticket_count.nil? ? p['resolved_ticket_count'] : resolved_ticket_count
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_draft')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_draft(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Knowledge-gap draft #{id} not found" unless deleted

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

      def build_draft_payload(tenant_id:, gap_cluster_key:, article_title:, draft_markdown:,
                              human_approved:, resolved_ticket_count:)
        cluster_key = gap_cluster_key.to_s.strip
        raise ArgumentError, 'gap_cluster_key is required' if cluster_key.empty?

        title = article_title.to_s.strip
        raise ArgumentError, 'article_title is required' if title.empty?

        markdown = draft_markdown.to_s.strip
        raise ArgumentError, 'draft_markdown is required' if markdown.empty?

        unless [true, false].include?(human_approved)
          raise ArgumentError, 'human_approved must be a boolean'
        end

        unless resolved_ticket_count.is_a?(Integer) && resolved_ticket_count >= 1
          raise ArgumentError, 'resolved_ticket_count must be an Integer >= 1'
        end

        degraded = @degraded_registry.degraded?(tenant_id)
        publish_status = human_approved == true ? 'published' : 'draft_awaiting_review'
        expires_at_utc = (Time.now.utc + (REVIEW_EXPIRY_DAYS * 86_400)).iso8601

        {
          'contract_version' => CONTRACT_VERSION,
          'gap_cluster_key' => cluster_key,
          'article_title' => title,
          'draft_markdown' => markdown,
          'human_approved' => human_approved,
          'publish_status' => publish_status,
          'resolved_ticket_count' => resolved_ticket_count,
          'review_expiry_days' => REVIEW_EXPIRY_DAYS,
          'expires_at_utc' => expires_at_utc,
          'synthesis_mode' => degraded ? 'gap_queue_only' : 'r38_article_synthesizer',
          'degraded_mode' => degraded
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/knowledge-gap-drafter',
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
