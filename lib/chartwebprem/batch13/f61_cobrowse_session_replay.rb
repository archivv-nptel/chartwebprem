# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch13
    # R21-F61: Live Co-Browsing & Permissioned Session-Replay Peek
    # Attaches permissioned R07 session replays and live co-browsing with strict DOM input/card masking.
    class F61CobrowseSessionReplay
      FEATURE_ID = 'R21-F61'
      ENTITY_KEY = 'chartwebprem_cobrowse_sessions_f61'
      EVENT_TYPE = 'com.meridian.r21.live_co_browsing_permissioned_session_replay_peek.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      MANDATORY_MASK_SELECTORS = %w[input[type=password] [data-card-number] [data-cvv]].freeze

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_session(tenant_id:, actor_id:, conversation_id:, r07_replay_url:, customer_permission_granted:,
                         console_error_summary: '', masked_selectors: [], idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_session_payload(
            tenant_id: tenant_id,
            conversation_id: conversation_id,
            r07_replay_url: r07_replay_url,
            customer_permission_granted: customer_permission_granted,
            console_error_summary: console_error_summary,
            masked_selectors: masked_selectors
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_session')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_session(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Cobrowse session #{id} not found" unless record

        record
      end

      def list_sessions(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_session(tenant_id:, actor_id:, id:, expected_version:, console_error_summary: nil, masked_selectors: nil)
        guard_tenant!(tenant_id)
        existing = get_session(tenant_id: tenant_id, id: id)
        p = existing[:payload]
        updated_payload = build_session_payload(
          tenant_id: tenant_id,
          conversation_id: p['conversation_id'],
          r07_replay_url: p['r07_replay_url'],
          customer_permission_granted: p['customer_permission_granted'],
          console_error_summary: console_error_summary.nil? ? p['console_error_summary'] : console_error_summary,
          masked_selectors: masked_selectors.nil? ? p['masked_selectors'] : masked_selectors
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_session')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_session(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Cobrowse session #{id} not found" unless deleted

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

      def build_session_payload(tenant_id:, conversation_id:, r07_replay_url:, customer_permission_granted:,
                                console_error_summary:, masked_selectors:)
        conv = conversation_id.to_s.strip
        raise ArgumentError, 'conversation_id is required' if conv.empty?

        url = r07_replay_url.to_s.strip
        raise ArgumentError, 'r07_replay_url must be https' unless url.start_with?('https://')

        unless customer_permission_granted == true
          raise Chartwebprem::RuntimePrimitives::AuthorizationError, 'Explicit customer permission required for co-browse peek'
        end

        enforced_masks = (MANDATORY_MASK_SELECTORS + Array(masked_selectors).map(&:to_s)).uniq
        degraded = @degraded_registry.degraded?(tenant_id)

        {
          'contract_version' => CONTRACT_VERSION,
          'conversation_id' => conv,
          'r07_replay_url' => url,
          'customer_permission_granted' => true,
          'console_error_summary' => console_error_summary.to_s.strip,
          'masked_selectors' => enforced_masks,
          'pii_mask_enforced' => true,
          'stream_mode' => degraded ? 'metadata_only_no_dom_stream' : 'live_masked_dom_cobrowse',
          'degraded_mode' => degraded
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/cobrowse-session-replay',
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
