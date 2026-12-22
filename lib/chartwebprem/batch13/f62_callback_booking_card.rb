# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch13
    # R21-F62: One-Click R18 Callback & Screen-Share Booking Card
    # Embeds ticket-linked R18 callback and screen-share bookings with automatic no-show
    # ticket requeue safeguards and per-tenant degraded-mode async slot fallback.
    class F62CallbackBookingCard
      FEATURE_ID = 'R21-F62'
      ENTITY_KEY = 'chartwebprem_callback_bookings_f62'
      EVENT_TYPE = 'com.meridian.r21.one_click_r18_callback_screen_share_booking_card.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      MODES = %w[callback screen_share].freeze
      BOOKING_STATES = %w[scheduled completed no_show auto_requeued].freeze

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_booking(tenant_id:, actor_id:, ticket_id:, booking_mode:, scheduled_at_utc:,
                         booking_state: 'scheduled', no_show_requeue_enabled: true, idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_booking_payload(
            tenant_id: tenant_id,
            ticket_id: ticket_id,
            booking_mode: booking_mode,
            scheduled_at_utc: scheduled_at_utc,
            booking_state: booking_state,
            no_show_requeue_enabled: no_show_requeue_enabled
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_booking')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_booking(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Callback booking #{id} not found" unless record

        record
      end

      def list_bookings(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_booking(tenant_id:, actor_id:, id:, expected_version:, booking_mode: nil,
                         scheduled_at_utc: nil, booking_state: nil, no_show_requeue_enabled: nil)
        guard_tenant!(tenant_id)
        existing = get_booking(tenant_id: tenant_id, id: id)
        p = existing[:payload]
        updated_payload = build_booking_payload(
          tenant_id: tenant_id,
          ticket_id: p['ticket_id'],
          booking_mode: booking_mode.nil? ? p['booking_mode'] : booking_mode,
          scheduled_at_utc: scheduled_at_utc.nil? ? p['scheduled_at_utc'] : scheduled_at_utc,
          booking_state: booking_state.nil? ? p['booking_state'] : booking_state,
          no_show_requeue_enabled: no_show_requeue_enabled.nil? ? p['no_show_requeue_enabled'] : no_show_requeue_enabled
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_booking')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_booking(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Callback booking #{id} not found" unless deleted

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

      def build_booking_payload(tenant_id:, ticket_id:, booking_mode:, scheduled_at_utc:,
                                booking_state:, no_show_requeue_enabled:)
        tid = ticket_id.to_s.strip
        raise ArgumentError, 'ticket_id is required' if tid.empty?

        mode = booking_mode.to_s.strip
        raise ArgumentError, "Unsupported booking_mode: #{booking_mode}" unless MODES.include?(mode)

        scheduled_at = scheduled_at_utc.to_s.strip
        raise ArgumentError, 'scheduled_at_utc is required' if scheduled_at.empty?

        state = booking_state.to_s.strip
        raise ArgumentError, "Unsupported booking_state: #{booking_state}" unless BOOKING_STATES.include?(state)

        requeue_enabled = no_show_requeue_enabled == true
        auto_requeue = state == 'no_show' && requeue_enabled
        effective_state = auto_requeue ? 'auto_requeued' : state
        degraded = @degraded_registry.degraded?(tenant_id)

        {
          'contract_version' => CONTRACT_VERSION,
          'ticket_id' => tid,
          'booking_mode' => mode,
          'scheduled_at_utc' => scheduled_at,
          'booking_state' => state,
          'no_show_requeue_enabled' => requeue_enabled,
          'effective_state' => effective_state,
          'requeued_to_ticket' => auto_requeue,
          'embed_mode' => degraded ? 'async_slot_request' : 'r18_shadow_dom_instant',
          'degraded_mode' => degraded
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/callback-booking-card',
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
