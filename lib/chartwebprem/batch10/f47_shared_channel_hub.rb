# frozen_string_literal: true

require 'json'
require 'openssl'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch10
    # R21-F47: Native B2B Slack Connect & MS Teams Shared-Channel Hub
    # Manages authenticated shared-channel bindings with HMAC-SHA256 webhook attestation,
    # role-gated trigger modes, and degraded-mode outbound-only queueing.
    class F47SharedChannelHub
      FEATURE_ID = 'R21-F47'
      ENTITY_KEY = 'chartwebprem_shared_channels_f47'
      EVENT_TYPE = 'com.meridian.r21.native_b2b_slack_connect_ms_teams_shared_channel_hub.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      PLATFORMS = %w[slack_connect ms_teams].freeze
      TRIGGER_MODES = %w[emoji_reaction ai_intent all_threads].freeze

      def initialize(repo:, signing_secret_provider: nil, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @signing_secret_provider = signing_secret_provider
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_channel(tenant_id:, actor_id:, platform:, channel_id:, org_id:,
                         trigger_mode: 'emoji_reaction', allowed_roles: %w[administrator agent], idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_channel_payload(
            tenant_id: tenant_id,
            platform: platform,
            channel_id: channel_id,
            org_id: org_id,
            trigger_mode: trigger_mode,
            allowed_roles: allowed_roles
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_channel')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_channel(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Shared channel #{id} not found" unless record

        record
      end

      def list_channels(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_channel(tenant_id:, actor_id:, id:, expected_version:, trigger_mode: nil, allowed_roles: nil)
        guard_tenant!(tenant_id)
        existing = get_channel(tenant_id: tenant_id, id: id)
        p = existing[:payload]
        updated_payload = build_channel_payload(
          tenant_id: tenant_id,
          platform: p['platform'],
          channel_id: p['channel_id'],
          org_id: p['org_id'],
          trigger_mode: trigger_mode.nil? ? p['trigger_mode'] : trigger_mode,
          allowed_roles: allowed_roles.nil? ? p['allowed_roles'] : allowed_roles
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_channel')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_channel(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Shared channel #{id} not found" unless deleted

        { deleted: true, id: id.to_s, feature_id: FEATURE_ID }
      end

      def verify_channel_signature(record_payload, signature)
        return false unless record_payload.is_a?(Hash) && signature.is_a?(String) && !signature.empty?

        expected = OpenSSL::HMAC.hexdigest('SHA256', signing_secret!, canonical_channel_string(record_payload))
        constant_time_compare(expected, signature)
      end

      def total_usage(tenant_id:)
        @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
      end

      private

      def guard_tenant!(tenant_id)
        raise Chartwebprem::RuntimePrimitives::RateLimitError, 'Rate limit exceeded' unless @rate_limiter.allow?(tenant_id)
        raise Chartwebprem::RuntimePrimitives::CircuitOpenError, 'Circuit breaker open' if @circuit_breaker.open?(tenant_id)
      end

      def signing_secret!
        secret = @signing_secret_provider ? @signing_secret_provider.call.to_s : ENV['CHARTWEBPREM_SIGNING_SECRET'].to_s
        raise ArgumentError, 'Signing secret must be at least 32 bytes' if secret.bytesize < 32

        secret
      end

      def constant_time_compare(expected, provided)
        if Chartwebprem::RuntimePrimitives.respond_to?(:secure_compare)
          Chartwebprem::RuntimePrimitives.secure_compare(expected, provided)
        else
          expected.bytesize == provided.bytesize && OpenSSL.fixed_length_secure_compare(expected, provided)
        end
      end

      def canonical_channel_string(payload)
        normalized = {
          'contract_version' => fetch_field(payload, 'contract_version'),
          'platform' => fetch_field(payload, 'platform'),
          'channel_id' => fetch_field(payload, 'channel_id'),
          'org_id' => fetch_field(payload, 'org_id'),
          'trigger_mode' => fetch_field(payload, 'trigger_mode'),
          'allowed_roles' => Array(fetch_field(payload, 'allowed_roles')).map(&:to_s).sort,
          'sync_mode' => fetch_field(payload, 'sync_mode'),
          'degraded_mode' => fetch_field(payload, 'degraded_mode') ? true : false
        }
        JSON.generate(normalized)
      end

      def fetch_field(hash, key)
        hash.key?(key) ? hash[key] : hash[key.to_sym]
      end

      def build_channel_payload(tenant_id:, platform:, channel_id:, org_id:, trigger_mode:, allowed_roles:)
        plat = platform.to_s.strip
        raise ArgumentError, "Unsupported platform: #{platform}" unless PLATFORMS.include?(plat)

        cid = channel_id.to_s.strip
        raise ArgumentError, 'channel_id is required' if cid.empty?

        oid = org_id.to_s.strip
        raise ArgumentError, 'org_id is required' if oid.empty?

        mode = trigger_mode.to_s.strip
        raise ArgumentError, "Unsupported trigger_mode: #{trigger_mode}" unless TRIGGER_MODES.include?(mode)

        raise ArgumentError, 'allowed_roles must be a non-empty array' unless allowed_roles.is_a?(Array) && !allowed_roles.empty?

        roles = allowed_roles.map { |role| role.to_s.strip }.reject(&:empty?).uniq.sort
        raise ArgumentError, 'allowed_roles must be a non-empty array' if roles.empty?

        degraded = @degraded_registry.degraded?(tenant_id)
        sync_mode = degraded ? 'queue_outbound_only' : 'bidirectional_realtime'

        base_payload = {
          'contract_version' => CONTRACT_VERSION,
          'platform' => plat,
          'channel_id' => cid,
          'org_id' => oid,
          'trigger_mode' => mode,
          'allowed_roles' => roles,
          'sync_mode' => sync_mode,
          'degraded_mode' => degraded
        }
        signature = OpenSSL::HMAC.hexdigest('SHA256', signing_secret!, canonical_channel_string(base_payload))
        base_payload.merge('webhook_attestation_signature' => signature)
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/shared-channel-hub',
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
