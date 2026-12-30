# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch14
    # R21-F69: Multi-Brand, Multi-Language Help Centers & Custom Domains
    # Provisions brand-isolated help center portals with custom domains, SSL status, and locales.
    class F69MultibrandHelpCenters
      FEATURE_ID = 'R21-F69'
      ENTITY_KEY = 'chartwebprem_brand_portals_f69'
      EVENT_TYPE = 'com.meridian.r21.multi_brand_multi_language_help_centers_custom_domains.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      CUSTOM_DOMAIN_PATTERN = /\A[a-z0-9.-]+\.[a-z]{2,}\z/i

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_portal(tenant_id:, actor_id:, brand_slug:, custom_domain:, locales:,
                        ssl_status: 'provisioned', idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_portal_payload(
            tenant_id: tenant_id,
            brand_slug: brand_slug,
            custom_domain: custom_domain,
            locales: locales,
            ssl_status: ssl_status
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
        @repo.record_usage(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          actor_id: actor_id,
          units: 1,
          operation: 'create_portal'
        )
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_portal(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Brand portal #{id} not found" unless record

        record
      end

      def list_portals(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_portal(tenant_id:, actor_id:, id:, expected_version:,
                        brand_slug: nil, custom_domain: nil, locales: nil, ssl_status: nil)
        guard_tenant!(tenant_id)
        existing = get_portal(tenant_id: tenant_id, id: id)
        p = existing[:payload]
        updated_payload = build_portal_payload(
          tenant_id: tenant_id,
          brand_slug: brand_slug.nil? ? p['brand_slug'] : brand_slug,
          custom_domain: custom_domain.nil? ? p['custom_domain'] : custom_domain,
          locales: locales.nil? ? p['locales'] : locales,
          ssl_status: ssl_status.nil? ? p['ssl_status'] : ssl_status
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
        @repo.record_usage(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          actor_id: actor_id,
          units: 1,
          operation: 'update_portal'
        )
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_portal(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Brand portal #{id} not found" unless deleted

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

      def build_portal_payload(tenant_id:, brand_slug:, custom_domain:, locales:, ssl_status:)
        slug = brand_slug.to_s.strip
        raise ArgumentError, 'brand_slug is required' if slug.empty?

        domain = custom_domain.to_s.strip.downcase
        raise ArgumentError, 'custom_domain is invalid' unless CUSTOM_DOMAIN_PATTERN.match?(domain)

        raise ArgumentError, 'locales must be a non-empty Array' unless locales.is_a?(Array) && !locales.empty?

        normalized_locales = locales.map { |loc| loc.to_s.strip }.reject(&:empty?).uniq
        raise ArgumentError, 'locales must contain at least one locale code' if normalized_locales.empty?

        normalized_ssl = ssl_status.to_s.strip
        normalized_ssl = 'provisioned' if normalized_ssl.empty?
        degraded = @degraded_registry.degraded?(tenant_id)

        {
          'contract_version' => CONTRACT_VERSION,
          'brand_slug' => slug,
          'custom_domain' => domain,
          'brand_cookie_domain' => domain,
          'cookie_isolated' => true,
          'locales' => normalized_locales,
          'ssl_status' => normalized_ssl,
          'routing_mode' => degraded ? 'primary_brand_fallback' : 'custom_cname_ssl',
          'degraded_mode' => degraded
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/multibrand-help-centers',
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
