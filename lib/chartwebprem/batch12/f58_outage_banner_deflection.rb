# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch12
    # R21-F58: In-App Proactive Outage Banners & Incident Deflection
    # Publishes proactive outage banners only after explicit admin confirmation
    # to prevent false-outage alerts, with static status banner fallback in degraded mode.
    class F58OutageBannerDeflection
      FEATURE_ID = 'R21-F58'
      ENTITY_KEY = 'chartwebprem_outage_banners_f58'
      EVENT_TYPE = 'com.meridian.r21.in_app_proactive_outage_banners_incident_deflection.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      SEVERITIES = %w[minor major critical].freeze

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_banner(tenant_id:, actor_id:, incident_key:, org_scope:, severity:,
                        banner_message:, admin_confirmed: false, deflected_ticket_count: 0,
                        idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_banner_payload(
            tenant_id: tenant_id,
            incident_key: incident_key,
            org_scope: org_scope,
            severity: severity,
            banner_message: banner_message,
            admin_confirmed: admin_confirmed,
            deflected_ticket_count: deflected_ticket_count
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_banner')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_banner(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Outage banner #{id} not found" unless record

        record
      end

      def list_banners(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_banner(tenant_id:, actor_id:, id:, expected_version:, severity: nil,
                        banner_message: nil, admin_confirmed: nil, deflected_ticket_count: nil)
        guard_tenant!(tenant_id)
        existing = get_banner(tenant_id: tenant_id, id: id)
        p = existing[:payload]
        updated_payload = build_banner_payload(
          tenant_id: tenant_id,
          incident_key: p['incident_key'],
          org_scope: p['org_scope'],
          severity: severity.nil? ? p['severity'] : severity,
          banner_message: banner_message.nil? ? p['banner_message'] : banner_message,
          admin_confirmed: admin_confirmed.nil? ? p['admin_confirmed'] : admin_confirmed,
          deflected_ticket_count: deflected_ticket_count.nil? ? p['deflected_ticket_count'] : deflected_ticket_count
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_banner')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_banner(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Outage banner #{id} not found" unless deleted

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

      def build_banner_payload(tenant_id:, incident_key:, org_scope:, severity:,
                               banner_message:, admin_confirmed:, deflected_ticket_count:)
        inc_key = incident_key.to_s.strip
        raise ArgumentError, 'incident_key is required' if inc_key.empty?

        scope = org_scope.to_s.strip
        raise ArgumentError, 'org_scope is required' if scope.empty?

        sev = severity.to_s.strip
        raise ArgumentError, "Unsupported severity: #{severity}" unless SEVERITIES.include?(sev)

        message = banner_message.to_s.strip
        raise ArgumentError, 'banner_message is required' if message.empty?

        raise ArgumentError, 'admin_confirmed must be a boolean' unless [true, false].include?(admin_confirmed)

        deflected = Integer(deflected_ticket_count)
        raise ArgumentError, 'deflected_ticket_count must be >= 0' if deflected.negative?

        degraded = @degraded_registry.degraded?(tenant_id)
        status = admin_confirmed ? 'published_live' : 'draft_awaiting_admin_confirm'

        {
          'contract_version' => CONTRACT_VERSION,
          'incident_key' => inc_key,
          'org_scope' => scope,
          'severity' => sev,
          'banner_message' => message,
          'admin_confirmed' => admin_confirmed,
          'status' => status,
          'deflected_ticket_count' => deflected,
          'broadcast_mode' => degraded ? 'static_status_banner' : 'realtime_widget_push',
          'degraded_mode' => degraded
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/outage-banner-deflection',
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
