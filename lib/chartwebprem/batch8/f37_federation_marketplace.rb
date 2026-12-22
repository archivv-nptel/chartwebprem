# frozen_string_literal: true

require 'openssl'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'
require_relative '../auth_guard'

module Chartwebprem
  module Batch8
    # R21-F37: Cross-Org Federated Sharing & Data Marketplace
    # Deterministic capability handshake intersection, HMAC-SHA256 attestation signing
    # with constant-time verification, and strict degraded-mode write blocking.
    class F37FederationMarketplace
      FEATURE_ID = 'R21-F37'
      ENTITY_KEY = 'chartwebprem_ecosystem_federation_links_f37'
      EVENT_TYPE = 'com.meridian.r21.cross_org_federated_sharing_data_marketplace.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      SUPPORTED_CAPABILITIES = %w[kb_articles ticket_metrics sla_benchmarks redacted_transcripts].freeze
      ALLOWED_STATUSES = %w[active suspended revoked pending].freeze

      def initialize(repo:, signing_secret_provider: nil, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @signing_secret_provider = signing_secret_provider
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_link(tenant_id:, actor_id:, peer_org_id:, local_capabilities:, peer_capabilities:, status: 'active', idempotency_key: nil)
        guard_tenant!(tenant_id)
        guard_not_degraded!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_link_payload(
            tenant_id: tenant_id,
            peer_org_id: peer_org_id,
            local_capabilities: local_capabilities,
            peer_capabilities: peer_capabilities,
            status: status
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_link')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def verify_handshake(tenant_id:, peer_org_id:, negotiated_capabilities:, attestation:)
        guard_tenant!(tenant_id)
        peer = validate_peer_org_id!(peer_org_id)
        normalized = normalize_capabilities(negotiated_capabilities)
        if normalized.empty?
          return { valid: false, tenant_id: tenant_id.to_s, peer_org_id: peer, negotiated_capabilities: normalized }
        end

        expected = sign_handshake(tenant_id: tenant_id, peer_org_id: peer, negotiated: normalized)
        valid = Chartwebprem::AuthGuard.secure_compare(expected, attestation.to_s)
        { valid: valid, tenant_id: tenant_id.to_s, peer_org_id: peer, negotiated_capabilities: normalized }
      end

      def get_link(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Federation link #{id} not found" unless record

        record
      end

      def list_links(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_link(tenant_id:, actor_id:, id:, expected_version:, local_capabilities: nil, peer_capabilities: nil, status: nil)
        guard_tenant!(tenant_id)
        guard_not_degraded!(tenant_id)
        existing = get_link(tenant_id: tenant_id, id: id)
        current_payload = existing[:payload]
        peer = current_payload.fetch('peer_org_id')

        new_negotiated = if local_capabilities || peer_capabilities
                           local = local_capabilities || current_payload.fetch('negotiated_capabilities')
                           remote = peer_capabilities || current_payload.fetch('negotiated_capabilities')
                           negotiate_capabilities!(local, remote)
                         else
                           current_payload.fetch('negotiated_capabilities')
                         end

        new_status = status ? validate_status!(status) : current_payload.fetch('link_status')
        attestation = sign_handshake(tenant_id: tenant_id, peer_org_id: peer, negotiated: new_negotiated)

        updated_payload = current_payload.merge(
          'negotiated_capabilities' => new_negotiated,
          'handshake_attestation' => attestation,
          'link_status' => new_status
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_link')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_link(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Federation link #{id} not found" unless deleted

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

      def guard_not_degraded!(tenant_id)
        return unless @degraded_registry.degraded?(tenant_id)

        raise Chartwebprem::RuntimePrimitives::CircuitOpenError, "Tenant #{tenant_id} is in degraded mode; federation writes blocked"
      end

      def build_link_payload(tenant_id:, peer_org_id:, local_capabilities:, peer_capabilities:, status:)
        peer = validate_peer_org_id!(peer_org_id)
        negotiated = negotiate_capabilities!(local_capabilities, peer_capabilities)
        link_status = validate_status!(status)
        attestation = sign_handshake(tenant_id: tenant_id, peer_org_id: peer, negotiated: negotiated)

        {
          'contract_version' => CONTRACT_VERSION,
          'peer_org_id' => peer,
          'negotiated_capabilities' => negotiated,
          'handshake_attestation' => attestation,
          'link_status' => link_status,
          'degraded_mode' => false
        }
      end

      def validate_peer_org_id!(peer_org_id)
        peer = peer_org_id.to_s.strip
        raise ArgumentError, 'peer_org_id cannot be blank' if peer.empty?

        peer
      end

      def normalize_capabilities(capabilities)
        Array(capabilities).map { |cap| cap.to_s.strip.downcase }.reject(&:empty?).uniq.sort
      end

      def negotiate_capabilities!(local_capabilities, peer_capabilities)
        local = normalize_capabilities(local_capabilities)
        peer = normalize_capabilities(peer_capabilities)
        negotiated = ((local & peer) & SUPPORTED_CAPABILITIES).sort
        raise ArgumentError, 'No mutually supported capabilities negotiated' if negotiated.empty?

        negotiated
      end

      def validate_status!(status)
        clean = status.to_s.strip.downcase
        raise ArgumentError, "Unsupported link status: #{status}" unless ALLOWED_STATUSES.include?(clean)

        clean
      end

      def sign_handshake(tenant_id:, peer_org_id:, negotiated:)
        secret = resolve_signing_secret!
        OpenSSL::HMAC.hexdigest('SHA256', secret, "#{tenant_id}:#{peer_org_id}:#{negotiated.join(',')}")
      end

      def resolve_signing_secret!
        secret = @signing_secret_provider ? @signing_secret_provider.call.to_s : ENV['CHARTWEBPREM_SIGNING_SECRET'].to_s
        raise ArgumentError, 'CHARTWEBPREM_SIGNING_SECRET must be at least 32 bytes' if secret.bytesize < 32

        secret
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/federation-marketplace',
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
