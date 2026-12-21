# frozen_string_literal: true

require 'base64'
require 'digest'
require 'openssl'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch15
    # R21-F71: Real-Time PII/PCI Auto-Redaction & HIPAA Vault Mode
    # Masks credit-card PANs & SSNs with order-ID allowlist and seals raw text in AES-256-GCM HIPAA vault.
    class F71PiiPciRedactionVault
      FEATURE_ID = 'R21-F71'
      ENTITY_KEY = 'chartwebprem_pii_vault_f71'
      EVENT_TYPE = 'com.meridian.r21.real_time_pii_pci_auto_redaction_hipaa_vault_mode.v1'
      CONTRACT_VERSION = 'internal.core.v1'

      PAN_REGEX = /\b(?:\d[ -]*?){13,16}\b/
      SSN_REGEX = /\b\d{3}-\d{2}-\d{4}\b/

      def initialize(repo:, vault_secret: nil, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @vault_secret = vault_secret
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_redaction(tenant_id:, actor_id:, conversation_ref:, raw_text:, hipaa_vault_enabled: true,
                           allowlist_prefixes: ['ORD-'], idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_redaction_payload(
            tenant_id: tenant_id,
            conversation_ref: conversation_ref,
            raw_text: raw_text,
            hipaa_vault_enabled: hipaa_vault_enabled,
            allowlist_prefixes: allowlist_prefixes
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_redaction')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_redaction(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "PII vault record #{id} not found" unless record

        record
      end

      def list_redactions(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_redaction(tenant_id:, actor_id:, id:, expected_version:, hipaa_vault_enabled: nil)
        guard_tenant!(tenant_id)
        existing = get_redaction(tenant_id: tenant_id, id: id)
        updated_payload = existing[:payload].merge(
          'hipaa_vault_enabled' => hipaa_vault_enabled.nil? ? existing[:payload]['hipaa_vault_enabled'] : (hipaa_vault_enabled == true)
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_redaction')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_redaction(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "PII vault record #{id} not found" unless deleted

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

      def build_redaction_payload(tenant_id:, conversation_ref:, raw_text:, hipaa_vault_enabled:, allowlist_prefixes:)
        conv = conversation_ref.to_s.strip
        raise ArgumentError, 'conversation_ref is required' if conv.empty?

        text = raw_text.to_s
        raise ArgumentError, 'raw_text is required' if text.strip.empty?

        prefixes = Array(allowlist_prefixes).map(&:to_s).reject(&:empty?)
        redactions = 0
        masked = text.gsub(SSN_REGEX) do
          redactions += 1
          '[REDACTED-SSN]'
        end
        masked = masked.gsub(PAN_REGEX) do |match|
          idx = Regexp.last_match.begin(0)
          before = masked[0...idx]
          if prefixes.any? { |pref| before.end_with?(pref) }
            match
          else
            redactions += 1
            '[REDACTED-PAN]'
          end
        end

        degraded = @degraded_registry.degraded?(tenant_id)
        vault_blob = hipaa_vault_enabled == true ? encrypt_aes_gcm(text) : nil

        {
          'contract_version' => CONTRACT_VERSION,
          'conversation_ref' => conv,
          'redacted_text' => masked,
          'redactions_count' => redactions,
          'hipaa_vault_enabled' => hipaa_vault_enabled == true,
          'vault_cipher' => vault_blob ? 'aes-256-gcm' : nil,
          'vault_ciphertext_b64' => vault_blob&.dig(:ciphertext_b64),
          'vault_iv_b64' => vault_blob&.dig(:iv_b64),
          'vault_tag_b64' => vault_blob&.dig(:tag_b64),
          'redaction_mode' => degraded ? 'strict_regex_only' : 'r38_ner_plus_regex',
          'degraded_mode' => degraded
        }
      end

      def encrypt_aes_gcm(plaintext)
        secret = (@vault_secret || ENV.fetch('CHARTWEBPREM_SIGNING_SECRET')).to_s
        raise ArgumentError, 'CHARTWEBPREM_SIGNING_SECRET must be at least 32 characters' if secret.bytesize < 32

        cipher = OpenSSL::Cipher.new('aes-256-gcm')
        cipher.encrypt
        cipher.key = Digest::SHA256.digest(secret)
        iv = cipher.random_iv
        encrypted = cipher.update(plaintext) + cipher.final
        {
          ciphertext_b64: Base64.strict_encode64(encrypted),
          iv_b64: Base64.strict_encode64(iv),
          tag_b64: Base64.strict_encode64(cipher.auth_tag)
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/pii-pci-redaction-vault',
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
