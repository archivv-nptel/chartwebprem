# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module RuntimePrimitives
    class AuthorizationError < StandardError; end unless const_defined?(:AuthorizationError)
  end

  module Batch10
    # R21-F50: Unified Customer Portal & Org-Wide Ticket Sharing
    # Enforces strict org_id RLS, role-based org-wide ticket visibility (org_admin/cio_viewer),
    # degraded-mode portal_read_only fallback, idempotency, optimistic locking, and CloudEvents 1.0.
    class F50CustomerPortal
      FEATURE_ID = 'R21-F50'
      ENTITY_KEY = 'chartwebprem_customer_portal_orgs_f50'
      EVENT_TYPE = 'com.meridian.r21.unified_customer_portal_org_wide_ticket_sharing.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      ORG_ROLES = %w[member org_admin cio_viewer].freeze

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_portal(tenant_id:, actor_id:, org_id:, portal_slug:, org_role:,
                        sso_required: true, shared_ticket_ids: [], idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_portal_payload(
            tenant_id: tenant_id,
            org_id: org_id,
            portal_slug: portal_slug,
            org_role: org_role,
            sso_required: sso_required,
            shared_ticket_ids: shared_ticket_ids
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_portal')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_portal(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Portal #{id} not found" unless record

        record
      end

      def get_portal_for_org(tenant_id:, id:, requester_org_id:)
        guard_tenant!(tenant_id)
        record = get_portal(tenant_id: tenant_id, id: id)
        return record if record[:payload]['org_id'] == requester_org_id.to_s

        raise Chartwebprem::RuntimePrimitives::AuthorizationError, 'Cross-org portal access denied (org_id RLS)'
      end

      def list_portals(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_portal(tenant_id:, actor_id:, id:, expected_version:,
                        portal_slug: nil, org_role: nil, sso_required: nil, shared_ticket_ids: nil)
        guard_tenant!(tenant_id)
        existing = get_portal(tenant_id: tenant_id, id: id)
        p = existing[:payload]
        updated_payload = build_portal_payload(
          tenant_id: tenant_id,
          org_id: p['org_id'],
          portal_slug: portal_slug.nil? ? p['portal_slug'] : portal_slug,
          org_role: org_role.nil? ? p['org_role'] : org_role,
          sso_required: sso_required.nil? ? p['sso_required'] : sso_required,
          shared_ticket_ids: shared_ticket_ids.nil? ? p['shared_ticket_ids'] : shared_ticket_ids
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_portal')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_portal(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Portal #{id} not found" unless deleted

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

      def build_portal_payload(tenant_id:, org_id:, portal_slug:, org_role:, sso_required:, shared_ticket_ids:)
        normalized_org_id = org_id.to_s.strip
        raise ArgumentError, 'org_id is required' if normalized_org_id.empty?

        slug = portal_slug.to_s.strip
        raise ArgumentError, 'portal_slug is required' if slug.empty?

        role = org_role.to_s.strip
        raise ArgumentError, "Invalid org_role: #{org_role}" unless ORG_ROLES.include?(role)

        raise ArgumentError, 'sso_required must be a boolean' unless [true, false].include?(sso_required)
        raise ArgumentError, 'shared_ticket_ids must be an Array of strings' unless shared_ticket_ids.is_a?(Array)

        tickets = shared_ticket_ids.map { |tid| tid.to_s.strip }.reject(&:empty?).uniq
        degraded = @degraded_registry.degraded?(tenant_id)
        portal_mode = degraded ? 'portal_read_only' : 'full_self_serve'

        {
          'contract_version' => CONTRACT_VERSION,
          'org_id' => normalized_org_id,
          'portal_slug' => slug,
          'org_role' => role,
          'sso_required' => sso_required,
          'shared_ticket_ids' => tickets,
          'shared_ticket_count' => tickets.length,
          'org_wide_visibility' => %w[org_admin cio_viewer].include?(role),
          'portal_mode' => portal_mode,
          'degraded_mode' => degraded
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/customer-portal',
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
