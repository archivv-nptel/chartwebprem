# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch6
    # R21-F27: SSO SAML/OIDC, SCIM & Immutable Audit Log
    # Atomic SCIM group-to-ReBAC tuple mapping, SHA-256 hash-chained immutable
    # audit trail per sync record, degraded-mode mutation guard, and CloudEvents 1.0.
    class F27SsoScim
      FEATURE_ID = 'R21-F27'
      ENTITY_KEY = 'chartwebprem_enterprise_scim_sync_f27'
      EVENT_TYPE = 'com.meridian.r21.sso_saml_oidc_scim_immutable_audit_log.v1'
      CONTRACT_VERSION = 'contracts.auth.rebac.grpc.v1'
      ALLOWED_PROVIDERS = %w[saml2 oidc].freeze
      GENESIS_HASH = ('0' * 64)

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def map_scim_groups(tenant_id:, group_mappings:)
        tid = tenant_id.to_s.strip
        raise ArgumentError, 'tenant_id is required' if tid.empty?

        normalize_group_mappings(group_mappings).map do |group, role|
          "tenant:#{tid}#role_#{role}@group:#{group}"
        end
      end

      def verify_audit_chain(audit_chain)
        return false unless audit_chain.is_a?(Array) && !audit_chain.empty?

        expected_prev = GENESIS_HASH
        audit_chain.each_with_index do |entry, idx|
          return false unless entry.is_a?(Hash)

          seq = entry['seq'] || entry[:seq]
          action = (entry['action'] || entry[:action]).to_s
          actor_id = (entry['actor_id'] || entry[:actor_id]).to_s
          prev_hash = (entry['prev_hash'] || entry[:prev_hash]).to_s
          entry_hash = (entry['entry_hash'] || entry[:entry_hash]).to_s
          expected_seq = idx + 1

          return false unless seq.to_i == expected_seq && prev_hash == expected_prev

          computed = compute_entry_hash(prev_hash: prev_hash, seq: expected_seq, action: action, actor_id: actor_id)
          return false unless entry_hash == computed

          expected_prev = entry_hash
        end
        true
      end

      def create_sync(tenant_id:, actor_id:, provider:, issuer:, group_mappings: {}, external_id: nil, idempotency_key: nil)
        guard_tenant!(tenant_id)
        guard_degraded!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_create_payload(
            tenant_id: tenant_id,
            actor_id: actor_id,
            provider: provider,
            issuer: issuer,
            group_mappings: group_mappings,
            external_id: external_id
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_sync')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_sync(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "SCIM sync #{id} not found" unless record

        record
      end

      def list_syncs(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_sync(tenant_id:, actor_id:, id:, expected_version:, provider: nil, issuer: nil, group_mappings: nil, external_id: nil)
        guard_tenant!(tenant_id)
        guard_degraded!(tenant_id)
        existing = get_sync(tenant_id: tenant_id, id: id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_update_payload(
            tenant_id: tenant_id,
            actor_id: actor_id,
            existing_payload: existing[:payload],
            provider: provider,
            issuer: issuer,
            group_mappings: group_mappings,
            external_id: external_id
          )
        end

        updated = @repo.update_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          id: id,
          expected_version: expected_version,
          payload: payload
        )
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_sync')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_sync(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "SCIM sync #{id} not found" unless deleted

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

      def guard_degraded!(tenant_id)
        return unless @degraded_registry.degraded?(tenant_id)

        raise Chartwebprem::RuntimePrimitives::CircuitOpenError, "Tenant #{tenant_id} is in degraded mode; mutations blocked"
      end

      def validate_provider!(provider)
        normalized = provider.to_s.strip.downcase
        return normalized if ALLOWED_PROVIDERS.include?(normalized)

        raise ArgumentError, "Unsupported SSO provider: #{provider}. Allowed: #{ALLOWED_PROVIDERS.join(', ')}"
      end

      def validate_issuer!(issuer)
        clean = issuer.to_s.strip
        raise ArgumentError, 'issuer is required' if clean.empty?

        clean
      end

      def normalize_group_mappings(group_mappings)
        raise ArgumentError, 'group_mappings must be a Hash' unless group_mappings.is_a?(Hash)

        pairs = group_mappings.map do |group, role|
          clean_group = group.to_s.strip
          clean_role = role.to_s.strip
          raise ArgumentError, 'group and role must be non-empty' if clean_group.empty? || clean_role.empty?

          [clean_group, clean_role]
        end
        pairs.sort_by { |group, role| [group, role] }.to_h
      end

      def build_create_payload(tenant_id:, actor_id:, provider:, issuer:, group_mappings:, external_id:)
        clean_provider = validate_provider!(provider)
        clean_issuer = validate_issuer!(issuer)
        normalized_mappings = normalize_group_mappings(group_mappings)
        tuples = map_scim_groups(tenant_id: tenant_id, group_mappings: normalized_mappings)
        chain = [build_audit_entry(prev_hash: GENESIS_HASH, seq: 1, action: 'sync_created', actor_id: actor_id)]

        {
          'contract_version' => CONTRACT_VERSION,
          'provider' => clean_provider,
          'issuer' => clean_issuer,
          'external_id' => external_id&.to_s,
          'group_mappings' => normalized_mappings,
          'rebac_tuples' => tuples,
          'audit_chain' => chain
        }
      end

      def build_update_payload(tenant_id:, actor_id:, existing_payload:, provider:, issuer:, group_mappings:, external_id:)
        clean_provider = provider.nil? ? existing_payload['provider'] : validate_provider!(provider)
        clean_issuer = issuer.nil? ? existing_payload['issuer'] : validate_issuer!(issuer)
        raw_mappings = group_mappings.nil? ? (existing_payload['group_mappings'] || {}) : group_mappings
        normalized_mappings = normalize_group_mappings(raw_mappings)
        tuples = map_scim_groups(tenant_id: tenant_id, group_mappings: normalized_mappings)

        existing_chain = Array(existing_payload['audit_chain'])
        prev_hash = existing_chain.empty? ? GENESIS_HASH : (existing_chain.last['entry_hash'] || existing_chain.last[:entry_hash]).to_s
        next_seq = existing_chain.length + 1
        new_chain = existing_chain + [build_audit_entry(prev_hash: prev_hash, seq: next_seq, action: 'sync_updated', actor_id: actor_id)]

        {
          'contract_version' => CONTRACT_VERSION,
          'provider' => clean_provider,
          'issuer' => clean_issuer,
          'external_id' => external_id.nil? ? existing_payload['external_id'] : external_id.to_s,
          'group_mappings' => normalized_mappings,
          'rebac_tuples' => tuples,
          'audit_chain' => new_chain
        }
      end

      def build_audit_entry(prev_hash:, seq:, action:, actor_id:)
        clean_actor = actor_id.to_s
        clean_action = action.to_s
        {
          'seq' => seq,
          'action' => clean_action,
          'actor_id' => clean_actor,
          'prev_hash' => prev_hash,
          'entry_hash' => compute_entry_hash(prev_hash: prev_hash, seq: seq, action: clean_action, actor_id: clean_actor)
        }
      end

      def compute_entry_hash(prev_hash:, seq:, action:, actor_id:)
        Chartwebprem::RuntimePrimitives.sha256_hex("#{prev_hash}|#{seq}|#{action}|#{actor_id}")
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/sso-scim',
          subject: record[:id],
          tenant_id: record[:tenant_id],
          data: { action: action, version: record[:version], entity_key: ENTITY_KEY, contract_version: CONTRACT_VERSION }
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
