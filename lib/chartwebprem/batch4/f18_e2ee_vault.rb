# frozen_string_literal: true

require 'base64'
require 'json'
require 'openssl'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch4
    # R21-F18: R08 Zero-Knowledge E2EE Sensitive Vault Mode
    # Real AES-256-GCM authenticated encryption with per-tenant HMAC-SHA256 derived keys,
    # per-record random 12-byte IV, AAD bound to tenant_id:secret_name, and Zanzibar-style
    # actor relationship gating on decryption. Plaintext is never persisted.
    class F18E2eeVault
      FEATURE_ID = 'R21-F18'
      ENTITY_KEY = 'chartwebprem_security_audit_ledger_f18'
      EVENT_TYPE = 'com.meridian.r21.r08_zero_knowledge_e2ee_sensitive_vault_mode.v1'
      CONTRACT_VERSION = 'contracts.auth.rebac.grpc.v1'

      def initialize(repo:, signing_secret_provider: nil, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @signing_secret_provider = signing_secret_provider || -> { ENV['CHARTWEBPREM_SIGNING_SECRET'].to_s }
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_secret(tenant_id:, actor_id:, secret_name:, plaintext:, allowed_actors: [], idempotency_key: nil)
        guard_tenant!(tenant_id)
        clean_name = validate_non_empty!(secret_name, 'secret_name')
        validate_non_empty!(plaintext, 'plaintext')
        actors = normalize_actors(actor_id, allowed_actors)

        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          encrypt_payload(tenant_id: tenant_id, secret_name: clean_name, plaintext: plaintext.to_s, allowed_actors: actors)
        end

        record = @repo.create_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          entity_key: ENTITY_KEY,
          payload: payload,
          actor_id: actor_id,
          idempotency_key: idempotency_key
        )
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_secret')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_secret_metadata(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Secret #{id} not found" unless record

        record
      end

      def list_secrets(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_secret(tenant_id:, actor_id:, id:, expected_version:, plaintext:, allowed_actors: nil)
        guard_tenant!(tenant_id)
        validate_non_empty!(plaintext, 'plaintext')
        existing = get_secret_metadata(tenant_id: tenant_id, id: id)
        old = existing[:payload]
        actors = allowed_actors.nil? ? Array(old['allowed_actors']).map(&:to_s) : normalize_actors(actor_id, allowed_actors)

        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          encrypt_payload(tenant_id: tenant_id, secret_name: old['secret_name'], plaintext: plaintext.to_s, allowed_actors: actors)
        end

        updated = @repo.update_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          id: id,
          expected_version: expected_version,
          payload: payload
        )
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_secret')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_secret(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Secret #{id} not found" unless deleted

        { deleted: true, id: id.to_s, feature_id: FEATURE_ID }
      end

      def decrypt_secret(tenant_id:, actor_id:, id:)
        guard_tenant!(tenant_id)
        if @degraded_registry.degraded?(tenant_id)
          raise Chartwebprem::RuntimePrimitives::CircuitOpenError, 'Vault decryption blocked in degraded mode'
        end

        record = get_secret_metadata(tenant_id: tenant_id, id: id)
        payload = record[:payload]
        allowed = Array(payload['allowed_actors']).map(&:to_s)
        unless allowed.include?(actor_id.to_s)
          raise Chartwebprem::RuntimePrimitives::ForbiddenError, "Actor #{actor_id} is not authorized to decrypt secret #{id}"
        end

        plaintext, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          decrypt_payload(tenant_id: tenant_id, payload: payload)
        end

        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'decrypt_secret')
        {
          id: record[:id],
          secret_name: payload['secret_name'],
          plaintext: plaintext,
          version: record[:version],
          latency_ms: latency_ms
        }
      end

      def total_usage(tenant_id:)
        @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
      end

      private

      def guard_tenant!(tenant_id)
        raise Chartwebprem::RuntimePrimitives::RateLimitError, 'Rate limit exceeded' unless @rate_limiter.allow?(tenant_id)
        raise Chartwebprem::RuntimePrimitives::CircuitOpenError, 'Circuit breaker open' if @circuit_breaker.open?(tenant_id)
      end

      def master_secret!
        secret = @signing_secret_provider.call.to_s
        raise ArgumentError, 'Master signing secret must be at least 32 bytes' if secret.bytesize < 32

        secret
      end

      def derive_tenant_key(master_secret, tenant_id)
        OpenSSL::HMAC.digest('SHA256', master_secret, "e2ee-vault:#{tenant_id}")
      end

      def build_aad(tenant_id, secret_name)
        "#{tenant_id}:#{secret_name}"
      end

      def validate_non_empty!(value, field_name)
        clean = value.to_s.strip
        raise ArgumentError, "#{field_name} is required" if clean.empty?

        clean
      end

      def normalize_actors(actor_id, allowed_actors)
        ([actor_id.to_s] + Array(allowed_actors).map(&:to_s)).map(&:strip).reject(&:empty?).uniq
      end

      def encrypt_payload(tenant_id:, secret_name:, plaintext:, allowed_actors:)
        master = master_secret!
        key = derive_tenant_key(master, tenant_id)
        aad = build_aad(tenant_id, secret_name)

        cipher = OpenSSL::Cipher.new('aes-256-gcm')
        cipher.encrypt
        cipher.iv_len = 12
        iv = cipher.random_iv
        cipher.key = key
        cipher.auth_data = aad
        ciphertext = cipher.update(plaintext) + cipher.final
        auth_tag = cipher.auth_tag

        {
          'contract_version' => CONTRACT_VERSION,
          'secret_name' => secret_name,
          'algorithm' => 'AES-256-GCM',
          'ciphertext_b64' => Base64.strict_encode64(ciphertext),
          'iv_b64' => Base64.strict_encode64(iv),
          'auth_tag_b64' => Base64.strict_encode64(auth_tag),
          'aad_sha256' => Chartwebprem::RuntimePrimitives.sha256_hex(aad),
          'allowed_actors' => allowed_actors
        }
      end

      def decrypt_payload(tenant_id:, payload:)
        master = master_secret!
        key = derive_tenant_key(master, tenant_id)
        aad = build_aad(tenant_id, payload.fetch('secret_name'))
        expected_aad_hash = Chartwebprem::RuntimePrimitives.sha256_hex(aad)
        raise OpenSSL::Cipher::CipherError, 'AAD digest mismatch' unless payload['aad_sha256'].to_s == expected_aad_hash

        decipher = OpenSSL::Cipher.new('aes-256-gcm')
        decipher.decrypt
        decipher.iv_len = 12
        decipher.key = key
        decipher.iv = Base64.strict_decode64(payload.fetch('iv_b64'))
        decipher.auth_tag = Base64.strict_decode64(payload.fetch('auth_tag_b64'))
        decipher.auth_data = aad
        decipher.update(Base64.strict_decode64(payload.fetch('ciphertext_b64'))) + decipher.final
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/e2ee-vault',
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
