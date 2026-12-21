# frozen_string_literal: true

require 'openssl'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'
require_relative '../auth_guard'

module Chartwebprem
  module Batch6
    # R21-F26: R25 Branded Email Edge & Inbound Reply Pipe
    # Real HMAC-SHA256 reply-token signing & constant-time verification, MTA-STS validation,
    # and degraded-mode deferred-queue fallback.
    class F26EmailEdge
      FEATURE_ID = 'R21-F26'
      ENTITY_KEY = 'chartwebprem_comms_delivery_log_f26'
      EVENT_TYPE = 'com.meridian.r21.r25_branded_email_edge_inbound_reply_pipe.v1'
      CONTRACT_VERSION = 'contracts.download.rpc.v1'
      ALLOWED_MTA_STS = %w[enforce testing none].freeze
      DOMAIN_RE = /\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+\z/

      def initialize(repo:, signing_secret_provider: nil, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @signing_secret_provider = signing_secret_provider
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_delivery(tenant_id:, actor_id:, sender_domain:, recipient_email:, conversation_id:, mta_sts_mode: 'enforce', idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_delivery_payload(
            tenant_id: tenant_id,
            sender_domain: sender_domain,
            recipient_email: recipient_email,
            conversation_id: conversation_id,
            mta_sts_mode: mta_sts_mode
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_delivery')
        build_envelope(record: record, latency_ms: latency_ms, action: 'enqueued')
      end

      def verify_inbound_reply(tenant_id:, conversation_id:, reply_token:)
        guard_tenant!(tenant_id)
        expected = sign_reply_token(tenant_id: tenant_id, conversation_id: conversation_id)
        valid = Chartwebprem::AuthGuard.secure_compare(expected, reply_token.to_s)
        { valid: valid, tenant_id: tenant_id.to_s, conversation_id: conversation_id.to_s }
      end

      def get_delivery(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Delivery #{id} not found" unless record

        record
      end

      def list_deliveries(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_delivery(tenant_id:, actor_id:, id:, expected_version:, mta_sts_mode: nil, status: nil)
        guard_tenant!(tenant_id)
        existing = get_delivery(tenant_id: tenant_id, id: id)
        new_mode = mta_sts_mode ? validate_mta_sts!(mta_sts_mode) : existing[:payload]['mta_sts_mode']
        new_status = status ? status.to_s.strip : existing[:payload]['delivery_status']
        raise ArgumentError, 'status cannot be empty' if new_status.empty?

        updated_payload = existing[:payload].merge('mta_sts_mode' => new_mode, 'delivery_status' => new_status)
        updated, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          @repo.update_state(
            tenant_id: tenant_id,
            feature_id: FEATURE_ID,
            id: id,
            expected_version: expected_version,
            payload: updated_payload
          )
        end
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_delivery')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_delivery(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Delivery #{id} not found" unless deleted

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

      def build_delivery_payload(tenant_id:, sender_domain:, recipient_email:, conversation_id:, mta_sts_mode:)
        domain = sender_domain.to_s.strip.downcase
        raise ArgumentError, 'Invalid sender_domain' unless DOMAIN_RE.match?(domain)

        recipient = recipient_email.to_s.strip.downcase
        raise ArgumentError, 'Invalid recipient_email' unless recipient.include?('@') && recipient.length >= 5

        conv = conversation_id.to_s.strip
        raise ArgumentError, 'conversation_id is required' if conv.empty?

        mode = validate_mta_sts!(mta_sts_mode)
        degraded = @degraded_registry.degraded?(tenant_id)
        token = sign_reply_token(tenant_id: tenant_id, conversation_id: conv)

        {
          'contract_version' => CONTRACT_VERSION,
          'sender_domain' => domain,
          'recipient_sha256' => Chartwebprem::RuntimePrimitives.sha256_hex(recipient),
          'conversation_id' => conv,
          'mta_sts_mode' => mode,
          'reply_token' => token,
          'reply_to_address' => "reply+#{conv}.#{token[0, 16]}@#{domain}",
          'delivery_status' => degraded ? 'deferred_queue' : 'enqueued',
          'degraded_mode' => degraded
        }
      end

      def validate_mta_sts!(mode)
        clean = mode.to_s.strip.downcase
        raise ArgumentError, "Unsupported mta_sts_mode: #{mode}" unless ALLOWED_MTA_STS.include?(clean)

        clean
      end

      def sign_reply_token(tenant_id:, conversation_id:)
        secret = resolve_signing_secret!
        OpenSSL::HMAC.hexdigest('SHA256', secret, "#{tenant_id}:#{conversation_id}")
      end

      def resolve_signing_secret!
        secret = @signing_secret_provider ? @signing_secret_provider.call.to_s : ENV['CHARTWEBPREM_SIGNING_SECRET'].to_s
        raise Chartwebprem::AuthGuard::AuthError, 'CHARTWEBPREM_SIGNING_SECRET must be >= 32 bytes' if secret.bytesize < 32

        secret
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/email-edge',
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
