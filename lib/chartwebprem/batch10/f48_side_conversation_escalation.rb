# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch10
    # R21-F48: Side-Conversation Engineering Escalation (R11/R40)
    # Strips customer email and phone PII from repro summaries before persistence,
    # enforces tracker/status allowlists, and falls back to local_side_thread_only in degraded mode.
    class F48SideConversationEscalation
      FEATURE_ID = 'R21-F48'
      ENTITY_KEY = 'chartwebprem_side_escalations_f48'
      EVENT_TYPE = 'com.meridian.r21.side_conversation_engineering_escalation.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      TRACKERS = %w[jira plane github].freeze
      STATUSES = %w[open in_progress fixed closed].freeze
      EMAIL_REGEX = /[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}/i
      PHONE_REGEX = /\b\+?\d[\d\-\s]{7,}\d\b/

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_escalation(tenant_id:, actor_id:, ticket_id:, tracker:, external_issue_key:,
                            repro_summary:, engineering_status: 'open', idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_escalation_payload(
            tenant_id: tenant_id,
            ticket_id: ticket_id,
            tracker: tracker,
            external_issue_key: external_issue_key,
            repro_summary: repro_summary,
            engineering_status: engineering_status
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
          operation: 'create_escalation'
        )
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_escalation(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Escalation #{id} not found" unless record

        record
      end

      def list_escalations(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_escalation(tenant_id:, actor_id:, id:, expected_version:, repro_summary: nil, engineering_status: nil)
        guard_tenant!(tenant_id)
        existing = get_escalation(tenant_id: tenant_id, id: id)
        p = existing[:payload]
        updated_payload = build_escalation_payload(
          tenant_id: tenant_id,
          ticket_id: p['ticket_id'],
          tracker: p['tracker'],
          external_issue_key: p['external_issue_key'],
          repro_summary: repro_summary.nil? ? p['repro_summary'] : repro_summary,
          engineering_status: engineering_status.nil? ? p['engineering_status'] : engineering_status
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
          operation: 'update_escalation'
        )
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_escalation(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Escalation #{id} not found" unless deleted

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

      def build_escalation_payload(tenant_id:, ticket_id:, tracker:, external_issue_key:, repro_summary:, engineering_status:)
        t_id = ticket_id.to_s.strip
        raise ArgumentError, 'ticket_id is required' if t_id.empty?

        trk = tracker.to_s.strip
        raise ArgumentError, "Unsupported tracker: #{tracker}" unless TRACKERS.include?(trk)

        issue_key = external_issue_key.to_s.strip
        raise ArgumentError, 'external_issue_key is required' if issue_key.empty?

        raw_summary = repro_summary.to_s.strip
        raise ArgumentError, 'repro_summary is required' if raw_summary.empty?

        status = engineering_status.to_s.strip
        raise ArgumentError, "Unsupported engineering_status: #{engineering_status}" unless STATUSES.include?(status)

        sanitized_summary = strip_pii(raw_summary)
        degraded = @degraded_registry.degraded?(tenant_id)
        sync_mode = degraded ? 'local_side_thread_only' : 'bidirectional_webhook'

        {
          'contract_version' => CONTRACT_VERSION,
          'ticket_id' => t_id,
          'tracker' => trk,
          'external_issue_key' => issue_key,
          'repro_summary' => sanitized_summary,
          'engineering_status' => status,
          'pii_stripped' => true,
          'webhook_sync_mode' => sync_mode,
          'degraded_mode' => degraded
        }
      end

      def strip_pii(text)
        text.gsub(EMAIL_REGEX, '[REDACTED_EMAIL]').gsub(PHONE_REGEX, '[REDACTED_PHONE]')
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/side-conversation-escalation',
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
