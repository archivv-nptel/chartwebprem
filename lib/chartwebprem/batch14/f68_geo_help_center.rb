# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch14
    # R21-F68: GEO-Ready Help Center llms.txt, .md & R24 Hybrid Search
    # Renders public help center articles into llms.txt/markdown exports with SHA-256 digests and R24 search mode.
    class F68GeoHelpCenter
      FEATURE_ID = 'R21-F68'
      ENTITY_KEY = 'chartwebprem_geo_exports_f68'
      EVENT_TYPE = 'com.meridian.r21.geo_ready_help_center_llms_txt_md_r24_hybrid_search.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      EXPORT_FORMATS = %w[llms_txt markdown].freeze

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_export(tenant_id:, actor_id:, portal_slug:, export_format:, visibility:, articles:, idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_export_payload(
            tenant_id: tenant_id,
            portal_slug: portal_slug,
            export_format: export_format,
            visibility: visibility,
            articles: articles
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_export')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_export(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "GEO export #{id} not found" unless record

        record
      end

      def list_exports(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_export(tenant_id:, actor_id:, id:, expected_version:, export_format: nil, articles: nil)
        guard_tenant!(tenant_id)
        existing = get_export(tenant_id: tenant_id, id: id)
        p = existing[:payload]
        updated_payload = build_export_payload(
          tenant_id: tenant_id,
          portal_slug: p['portal_slug'],
          export_format: export_format.nil? ? p['export_format'] : export_format,
          visibility: p['visibility'],
          articles: articles.nil? ? p['articles'] : articles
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_export')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_export(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "GEO export #{id} not found" unless deleted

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

      def build_export_payload(tenant_id:, portal_slug:, export_format:, visibility:, articles:)
        slug = portal_slug.to_s.strip
        raise ArgumentError, 'portal_slug is required' if slug.empty?

        fmt = export_format.to_s.strip
        raise ArgumentError, "export_format must be one of: #{EXPORT_FORMATS.join(', ')}" unless EXPORT_FORMATS.include?(fmt)

        vis = visibility.to_s.strip
        unless vis == 'public'
          raise Chartwebprem::RuntimePrimitives::AuthorizationError, 'Only public portals may be exported to prevent private doc leaks'
        end

        normalized_articles = normalize_articles!(articles)
        lines = normalized_articles.map { |article| "- [#{article['title']}](#{article['url']})" }
        rendered_llms_txt = "# #{slug}\n#{lines.join("\n")}"
        content_sha256 = Chartwebprem::RuntimePrimitives.sha256_hex(rendered_llms_txt)
        degraded = @degraded_registry.degraded?(tenant_id)

        {
          'contract_version' => CONTRACT_VERSION,
          'portal_slug' => slug,
          'export_format' => fmt,
          'visibility' => vis,
          'articles' => normalized_articles,
          'rendered_llms_txt' => rendered_llms_txt,
          'content_sha256' => content_sha256,
          'search_mode' => degraded ? 'static_llms_txt_cache' : 'r24_hybrid_edge_search',
          'degraded_mode' => degraded
        }
      end

      def normalize_articles!(articles)
        raise ArgumentError, 'articles must be a non-empty Array' unless articles.is_a?(Array) && !articles.empty?

        articles.map do |entry|
          raise ArgumentError, 'each article must be a Hash with title and url' unless entry.is_a?(Hash)

          title = (entry['title'] || entry[:title]).to_s.strip
          url = (entry['url'] || entry[:url]).to_s.strip
          raise ArgumentError, 'each article must include non-empty title and url' if title.empty? || url.empty?

          { 'title' => title, 'url' => url }
        end
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/geo-help-center',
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
