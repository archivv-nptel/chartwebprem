# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module RuntimePrimitives
    class AuthorizationError < ForbiddenError; end unless defined?(AuthorizationError)
  end

  module Batch15
    # R21-F75: Automated Refund, Order & Subscription Sidebar Apps
    # Validates commerce provider/action payloads, enforces R22 refund caps,
    # and degrades gracefully to cached order snapshots per tenant.
    class F75CommerceSidebarApps
      FEATURE_ID = 'R21-F75'
      ENTITY_KEY = 'chartwebprem_commerce_actions_f75'
      EVENT_TYPE = 'com.meridian.r21.automated_refund_order_subscription_sidebar_apps.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      PROVIDERS = %w[stripe shopify chargebee].freeze
      ACTIONS = %w[refund cancel_subscription reship_order inspect_order].freeze

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_action(tenant_id:, actor_id:, provider:, action_type:, order_reference:,
                        refund_amount_cents: 0, max_refund_cap_cents: 50_000, idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_action_payload(
            tenant_id: tenant_id,
            provider: provider,
            action_type: action_type,
            order_reference: order_reference,
            refund_amount_cents: refund_amount_cents,
            max_refund_cap_cents: max_refund_cap_cents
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
          operation: 'create_action'
        )
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_action(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Commerce action #{id} not found" unless record

        record
      end

      def list_actions(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_action(tenant_id:, actor_id:, id:, expected_version:, provider: nil,
                        action_type: nil, order_reference: nil, refund_amount_cents: nil,
                        max_refund_cap_cents: nil)
        guard_tenant!(tenant_id)
        existing = get_action(tenant_id: tenant_id, id: id)
        p = existing[:payload]
        updated_payload = build_action_payload(
          tenant_id: tenant_id,
          provider: provider.nil? ? p['provider'] : provider,
          action_type: action_type.nil? ? p['action_type'] : action_type,
          order_reference: order_reference.nil? ? p['order_reference'] : order_reference,
          refund_amount_cents: refund_amount_cents.nil? ? p['refund_amount_cents'] : refund_amount_cents,
          max_refund_cap_cents: max_refund_cap_cents.nil? ? p['max_refund_cap_cents'] : max_refund_cap_cents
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
          operation: 'update_action'
        )
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_action(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Commerce action #{id} not found" unless deleted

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

      def build_action_payload(tenant_id:, provider:, action_type:, order_reference:,
                               refund_amount_cents:, max_refund_cap_cents:)
        normalized_provider = provider.to_s.strip
        unless PROVIDERS.include?(normalized_provider)
          raise ArgumentError, "Unsupported provider: #{normalized_provider}"
        end

        normalized_action = action_type.to_s.strip
        unless ACTIONS.include?(normalized_action)
          raise ArgumentError, "Unsupported action_type: #{normalized_action}"
        end

        order_ref = order_reference.to_s.strip
        raise ArgumentError, 'order_reference is required' if order_ref.empty?

        unless refund_amount_cents.is_a?(Integer) && refund_amount_cents >= 0
          raise ArgumentError, 'refund_amount_cents must be an Integer >= 0'
        end

        unless max_refund_cap_cents.is_a?(Integer) && max_refund_cap_cents >= 0
          raise ArgumentError, 'max_refund_cap_cents must be an Integer >= 0'
        end

        if normalized_action == 'refund' && refund_amount_cents > max_refund_cap_cents
          raise Chartwebprem::RuntimePrimitives::AuthorizationError, 'Refund exceeds R22 cap'
        end

        degraded = @degraded_registry.degraded?(tenant_id)
        sidebar_mode = degraded ? 'cached_order_snapshot' : 'live_commerce_proxy'

        {
          'contract_version' => CONTRACT_VERSION,
          'provider' => normalized_provider,
          'action_type' => normalized_action,
          'order_reference' => order_ref,
          'refund_amount_cents' => refund_amount_cents,
          'max_refund_cap_cents' => max_refund_cap_cents,
          'sidebar_mode' => sidebar_mode,
          'degraded_mode' => degraded
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/commerce-sidebar-apps',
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
