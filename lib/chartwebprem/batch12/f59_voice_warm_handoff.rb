# frozen_string_literal: true

require 'digest'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module RuntimePrimitives
    class AuthorizationError < ForbiddenError; end unless const_defined?(:AuthorizationError)
  end

  module Batch12
    # R21-F59: R27 LiveKit WebRTC/SIP Voice-Agent to Human Warm Handoff
    # Enforces R10 recording consent chime prior to handoff, computes SHA-256 digest
    # over the live call summary, and auto-switches to pstn_failover in degraded mode.
    class F59VoiceWarmHandoff
      FEATURE_ID = 'R21-F59'
      ENTITY_KEY = 'chartwebprem_voice_handoffs_f59'
      EVENT_TYPE = 'com.meridian.r21.r27_livekit_webrtc_sip_voice_agent_to_human_warm_handoff.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      TRANSPORTS = %w[webrtc sip pstn_failover].freeze

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_handoff(tenant_id:, actor_id:, call_session_id:, target_agent_id:, live_call_summary:,
                         recording_consent_chime_played:, transport: 'webrtc', idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_handoff_payload(
            tenant_id: tenant_id,
            call_session_id: call_session_id,
            target_agent_id: target_agent_id,
            live_call_summary: live_call_summary,
            recording_consent_chime_played: recording_consent_chime_played,
            transport: transport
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_handoff')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_handoff(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Voice warm handoff #{id} not found" unless record

        record
      end

      def list_handoffs(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_handoff(tenant_id:, actor_id:, id:, expected_version:, target_agent_id: nil,
                         live_call_summary: nil, transport: nil, recording_consent_chime_played: nil)
        guard_tenant!(tenant_id)
        existing = get_handoff(tenant_id: tenant_id, id: id)
        p = existing[:payload]
        chime_played = recording_consent_chime_played.nil? ? p['recording_consent_chime_played'] : recording_consent_chime_played
        updated_payload = build_handoff_payload(
          tenant_id: tenant_id,
          call_session_id: p['call_session_id'],
          target_agent_id: target_agent_id.nil? ? p['target_agent_id'] : target_agent_id,
          live_call_summary: live_call_summary.nil? ? p['live_call_summary'] : live_call_summary,
          recording_consent_chime_played: chime_played,
          transport: transport.nil? ? p['transport'] : transport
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_handoff')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_handoff(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Voice warm handoff #{id} not found" unless deleted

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

      def build_handoff_payload(tenant_id:, call_session_id:, target_agent_id:, live_call_summary:,
                                recording_consent_chime_played:, transport:)
        session_id = call_session_id.to_s.strip
        raise ArgumentError, 'call_session_id is required' if session_id.empty?

        agent_id = target_agent_id.to_s.strip
        raise ArgumentError, 'target_agent_id is required' if agent_id.empty?

        summary = live_call_summary.to_s.strip
        raise ArgumentError, 'live_call_summary is required' if summary.empty?

        selected_transport = transport.to_s.strip
        raise ArgumentError, "Unsupported transport: #{transport}" unless TRANSPORTS.include?(selected_transport)

        unless recording_consent_chime_played == true || recording_consent_chime_played == false
          raise ArgumentError, 'recording_consent_chime_played must be a boolean'
        end

        unless recording_consent_chime_played == true
          raise Chartwebprem::RuntimePrimitives::AuthorizationError, 'R10 recording consent chime required before handoff'
        end

        summary_sha256 = Digest::SHA256.hexdigest(summary)
        degraded = @degraded_registry.degraded?(tenant_id)
        effective_transport = degraded ? 'pstn_failover' : selected_transport

        {
          'contract_version' => CONTRACT_VERSION,
          'call_session_id' => session_id,
          'target_agent_id' => agent_id,
          'live_call_summary' => summary,
          'summary_sha256' => summary_sha256,
          'transport' => selected_transport,
          'effective_transport' => effective_transport,
          'recording_consent_chime_played' => true,
          'degraded_mode' => degraded
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/voice-warm-handoff',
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
