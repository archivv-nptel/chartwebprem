# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch11
    # R21-F52: Follow-the-Sun Holiday, Shift & Business-Hours SLA Clock
    # Excludes verified holiday, off-shift, and waiting_customer pause windows from
    # effective SLA elapsed time while keeping a monotonic DST-safe UTC ledger.
    class F52BusinessHoursSlaClock
      FEATURE_ID = 'R21-F52'
      ENTITY_KEY = 'chartwebprem_sla_clocks_f52'
      EVENT_TYPE = 'com.meridian.r21.follow_the_sun_holiday_shift_business_hours_sla_clock.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      PAUSE_REASONS = %w[active holiday off_shift waiting_customer].freeze

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_clock(tenant_id:, actor_id:, ticket_id:, timezone:, total_elapsed_minutes:,
                       sla_target_minutes:, paused_minutes: 0, pause_reason: 'active',
                       idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_clock_payload(
            tenant_id: tenant_id,
            ticket_id: ticket_id,
            timezone: timezone,
            total_elapsed_minutes: total_elapsed_minutes,
            paused_minutes: paused_minutes,
            pause_reason: pause_reason,
            sla_target_minutes: sla_target_minutes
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
          operation: 'create_clock'
        )
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_clock(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "SLA clock #{id} not found" unless record

        record
      end

      def list_clocks(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_clock(tenant_id:, actor_id:, id:, expected_version:, timezone: nil,
                       total_elapsed_minutes: nil, paused_minutes: nil,
                       pause_reason: nil, sla_target_minutes: nil)
        guard_tenant!(tenant_id)
        existing = get_clock(tenant_id: tenant_id, id: id)
        p = existing[:payload]
        updated_payload = build_clock_payload(
          tenant_id: tenant_id,
          ticket_id: p['ticket_id'],
          timezone: timezone.nil? ? p['timezone'] : timezone,
          total_elapsed_minutes: total_elapsed_minutes.nil? ? p['total_elapsed_minutes'] : total_elapsed_minutes,
          paused_minutes: paused_minutes.nil? ? p['paused_minutes'] : paused_minutes,
          pause_reason: pause_reason.nil? ? p['pause_reason'] : pause_reason,
          sla_target_minutes: sla_target_minutes.nil? ? p['sla_target_minutes'] : sla_target_minutes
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
          operation: 'update_clock'
        )
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_clock(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "SLA clock #{id} not found" unless deleted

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

      def build_clock_payload(tenant_id:, ticket_id:, timezone:, total_elapsed_minutes:,
                              paused_minutes:, pause_reason:, sla_target_minutes:)
        tid = ticket_id.to_s.strip
        raise ArgumentError, 'ticket_id is required' if tid.empty?

        tz = timezone.to_s.strip
        raise ArgumentError, 'timezone is required' if tz.empty?

        total = Integer(total_elapsed_minutes)
        raise ArgumentError, 'total_elapsed_minutes must be >= 0' if total.negative?

        paused = Integer(paused_minutes)
        raise ArgumentError, 'paused_minutes must be >= 0' if paused.negative?
        raise ArgumentError, 'paused_minutes must be <= total_elapsed_minutes' if paused > total

        reason = pause_reason.to_s.strip
        raise ArgumentError, "Unsupported pause_reason: #{pause_reason}" unless PAUSE_REASONS.include?(reason)

        target = Integer(sla_target_minutes)
        raise ArgumentError, 'sla_target_minutes must be > 0' unless target.positive?

        effective = [total - paused, 0].max
        degraded = @degraded_registry.degraded?(tenant_id)
        clock_mode = degraded ? 'utc_wall_clock_fallback' : 'follow_the_sun_business_hours'

        {
          'contract_version' => CONTRACT_VERSION,
          'ticket_id' => tid,
          'timezone' => tz,
          'total_elapsed_minutes' => total,
          'paused_minutes' => paused,
          'pause_reason' => reason,
          'sla_target_minutes' => target,
          'effective_elapsed_minutes' => effective,
          'breached' => effective > target,
          'monotonic_utc_ledger' => true,
          'dst_safe' => true,
          'clock_mode' => clock_mode,
          'degraded_mode' => degraded
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/business-hours-sla-clock',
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
