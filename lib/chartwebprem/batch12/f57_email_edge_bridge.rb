# frozen_string_literal: true

require 'digest'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch12
    # R21-F57: Transactional Email Edge Bridge R25 & Thread De-Duper
    # Enforces DMARC/DKIM authentication quarantine, Auto-Submitted mail-loop suppression,
    # degraded-mode edge retry queuing, and deterministic SHA-256 thread de-duplication.
    class F57EmailEdgeBridge
      FEATURE_ID = 'R21-F57'
      ENTITY_KEY = 'chartwebprem_email_threads_f57'
      EVENT_TYPE = 'com.meridian.r21.transactional_email_edge_bridge_r25_thread_de_duper.v1'
      CONTRACT_VERSION = 'internal.core.v1'

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def ingest_email(tenant_id:, actor_id:, message_id:, sender_email:, subject:,
                       in_reply_to: nil, dmarc_pass: true, dkim_pass: true, auto_submitted: 'no', idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_email_payload(
            tenant_id: tenant_id,
            message_id: message_id,
            sender_email: sender_email,
            subject: subject,
            in_reply_to: in_reply_to,
            dmarc_pass: dmarc_pass,
            dkim_pass: dkim_pass,
            auto_submitted: auto_submitted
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'ingest_email')
        build_envelope(record: record, latency_ms: latency_ms, action: 'ingested')
      end

      def get_email(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Email thread record #{id} not found" unless record

        record
      end

      def list_emails(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_email(tenant_id:, actor_id:, id:, expected_version:, subject: nil,
                       dmarc_pass: nil, dkim_pass: nil, auto_submitted: nil)
        guard_tenant!(tenant_id)
        existing = get_email(tenant_id: tenant_id, id: id)
        p = existing[:payload]
        updated_payload = build_email_payload(
          tenant_id: tenant_id,
          message_id: p['message_id'],
          sender_email: p['sender_email'],
          subject: subject.nil? ? p['subject'] : subject,
          in_reply_to: p['in_reply_to'],
          dmarc_pass: dmarc_pass.nil? ? p['dmarc_pass'] : dmarc_pass,
          dkim_pass: dkim_pass.nil? ? p['dkim_pass'] : dkim_pass,
          auto_submitted: auto_submitted.nil? ? p['auto_submitted'] : auto_submitted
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_email')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_email(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Email thread record #{id} not found" unless deleted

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

      def build_email_payload(tenant_id:, message_id:, sender_email:, subject:, in_reply_to:,
                              dmarc_pass:, dkim_pass:, auto_submitted:)
        msg_id = message_id.to_s.strip
        raise ArgumentError, 'message_id is required' if msg_id.empty?

        sender = sender_email.to_s.strip
        raise ArgumentError, 'sender_email is required' if sender.empty?

        subj = subject.to_s.strip
        raise ArgumentError, 'subject is required' if subj.empty?

        raise ArgumentError, 'dmarc_pass must be boolean' unless [true, false].include?(dmarc_pass)
        raise ArgumentError, 'dkim_pass must be boolean' unless [true, false].include?(dkim_pass)

        reply_to = in_reply_to.to_s.strip
        auto_sub = auto_submitted.to_s.strip
        auto_sub = 'no' if auto_sub.empty?
        degraded = @degraded_registry.degraded?(tenant_id)

        delivery_state = resolve_delivery_state(
          dmarc_pass: dmarc_pass,
          dkim_pass: dkim_pass,
          auto_submitted: auto_sub,
          degraded: degraded
        )
        thread_anchor = (reply_to.empty? ? msg_id : reply_to).downcase
        thread_key_sha256 = Digest::SHA256.hexdigest(thread_anchor)

        {
          'contract_version' => CONTRACT_VERSION,
          'message_id' => msg_id,
          'sender_email' => sender,
          'subject' => subj,
          'in_reply_to' => reply_to.empty? ? nil : reply_to,
          'dmarc_pass' => dmarc_pass,
          'dkim_pass' => dkim_pass,
          'auto_submitted' => auto_sub,
          'delivery_state' => delivery_state,
          'thread_key_sha256' => thread_key_sha256,
          'degraded_mode' => degraded
        }
      end

      def resolve_delivery_state(dmarc_pass:, dkim_pass:, auto_submitted:, degraded:)
        if !dmarc_pass || !dkim_pass
          'quarantined_auth_failed'
        elsif auto_submitted.downcase != 'no'
          'suppressed_auto_loop'
        elsif degraded
          'queued_edge_retry'
        else
          'delivered_threaded'
        end
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/email-edge-bridge',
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
