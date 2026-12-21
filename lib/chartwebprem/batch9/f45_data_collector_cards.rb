# frozen_string_literal: true

require 'base64'
require 'digest'
require 'openssl'
require 'securerandom'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch9
    # R21-F45: Multi-Turn Structured Data Collector Cards
    # Validates required/submitted slots, encrypts PII fields with AES-256-GCM,
    # enforces idempotency and optimistic locking, and falls back to conversational
    # text mode when a tenant is degraded.
    class F45DataCollectorCards
      FEATURE_ID = 'R21-F45'
      ENTITY_KEY = 'chartwebprem_data_collector_cards_f45'
      EVENT_TYPE = 'com.meridian.r21.multi_turn_structured_data_collector_cards.v1'
      CONTRACT_VERSION = 'internal.core.v1'

      def initialize(repo:, signing_secret_provider: nil, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @signing_secret_provider = signing_secret_provider || -> { ENV.fetch('CHARTWEBPREM_SIGNING_SECRET') }
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_card(tenant_id:, actor_id:, required_fields:, submitted_fields: {}, pii_fields: [], idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_card_payload(
            tenant_id: tenant_id,
            required_fields: required_fields,
            submitted_fields: submitted_fields,
            pii_fields: pii_fields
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_card')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_card(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Card #{id} not found" unless record

        record
      end

      def list_cards(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_card(tenant_id:, actor_id:, id:, expected_version:, submitted_fields: nil, required_fields: nil, pii_fields: nil)
        guard_tenant!(tenant_id)
        existing = get_card(tenant_id: tenant_id, id: id)
        current = existing[:payload]

        merged_required = required_fields.nil? ? current['required_fields'] : required_fields
        merged_pii = pii_fields.nil? ? current['pii_fields'] : pii_fields
        merged_submitted = (current['submitted_fields'] || {}).dup
        merged_encrypted = (current['encrypted_pii_fields'] || {}).dup

        incoming = submitted_fields.nil? ? {} : normalize_submitted_fields(submitted_fields)
        pii_list = normalize_field_names(merged_pii)
        incoming.each do |key, value|
          if pii_list.include?(key)
            merged_encrypted[key] = encrypt_pii_field(value)
            merged_submitted.delete(key)
          else
            merged_submitted[key] = value
          end
        end

        updated_payload = build_card_payload(
          tenant_id: tenant_id,
          required_fields: merged_required,
          submitted_fields: merged_submitted,
          pii_fields: pii_list,
          existing_encrypted_pii: merged_encrypted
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_card')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_card(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Card #{id} not found" unless deleted

        { deleted: true, id: id.to_s, feature_id: FEATURE_ID }
      end

      def decrypt_pii_field(encrypted_blob)
        raise ArgumentError, 'encrypted_blob must be a Hash' unless encrypted_blob.is_a?(Hash)

        iv_b64 = encrypted_blob['iv'] || encrypted_blob[:iv]
        tag_b64 = encrypted_blob['tag'] || encrypted_blob[:tag]
        ct_b64 = encrypted_blob['ct'] || encrypted_blob[:ct]
        raise ArgumentError, 'encrypted_blob missing iv, tag, or ct' if iv_b64.nil? || tag_b64.nil? || ct_b64.nil?

        decipher = OpenSSL::Cipher.new('aes-256-gcm')
        decipher.decrypt
        decipher.key = derive_encryption_key!
        decipher.iv = Base64.strict_decode64(iv_b64)
        decipher.auth_tag = Base64.strict_decode64(tag_b64)
        decipher.update(Base64.strict_decode64(ct_b64)) + decipher.final
      end

      def total_usage(tenant_id:)
        @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
      end

      private

      def guard_tenant!(tenant_id)
        raise Chartwebprem::RuntimePrimitives::RateLimitError, 'Rate limit exceeded' unless @rate_limiter.allow?(tenant_id)
        raise Chartwebprem::RuntimePrimitives::CircuitOpenError, 'Circuit breaker open' if @circuit_breaker.open?(tenant_id)
      end

      def derive_encryption_key!
        secret = @signing_secret_provider.call.to_s
        raise ArgumentError, 'Signing secret must be at least 32 bytes' if secret.bytesize < 32

        Digest::SHA256.digest(secret)
      end

      def encrypt_pii_field(plaintext)
        cipher = OpenSSL::Cipher.new('aes-256-gcm')
        cipher.encrypt
        cipher.key = derive_encryption_key!
        iv = SecureRandom.random_bytes(12)
        cipher.iv = iv
        ciphertext = cipher.update(plaintext.to_s) + cipher.final
        tag = cipher.auth_tag

        {
          'alg' => 'AES-256-GCM',
          'iv' => Base64.strict_encode64(iv),
          'tag' => Base64.strict_encode64(tag),
          'ct' => Base64.strict_encode64(ciphertext)
        }
      end

      def normalize_field_names(fields)
        Array(fields).map { |f| f.to_s.strip }.reject(&:empty?).uniq
      end

      def normalize_submitted_fields(submitted_fields)
        raise ArgumentError, 'submitted_fields must be a Hash' unless submitted_fields.is_a?(Hash)

        submitted_fields.each_with_object({}) do |(k, v), acc|
          key = k.to_s.strip
          next if key.empty?

          acc[key] = v
        end
      end

      def build_card_payload(tenant_id:, required_fields:, submitted_fields:, pii_fields:, existing_encrypted_pii: {})
        raise ArgumentError, 'required_fields must be an Array' unless required_fields.is_a?(Array)

        required = normalize_field_names(required_fields)
        raise ArgumentError, 'required_fields must be non-empty' if required.empty?

        raise ArgumentError, 'pii_fields must be an Array' unless pii_fields.is_a?(Array)

        pii_list = normalize_field_names(pii_fields)
        submitted = normalize_submitted_fields(submitted_fields)

        public_fields = {}
        encrypted_pii = existing_encrypted_pii.dup
        submitted.each do |key, value|
          if pii_list.include?(key)
            encrypted_pii[key] = encrypt_pii_field(value)
          else
            public_fields[key] = value
          end
        end

        submitted_keys = (public_fields.keys + encrypted_pii.keys).uniq
        missing_fields = required - submitted_keys
        degraded = @degraded_registry.degraded?(tenant_id)

        {
          'contract_version' => CONTRACT_VERSION,
          'required_fields' => required,
          'pii_fields' => pii_list,
          'submitted_fields' => public_fields,
          'encrypted_pii_fields' => encrypted_pii,
          'missing_fields' => missing_fields,
          'complete' => missing_fields.empty?,
          'render_mode' => degraded ? 'conversational_text_fallback' : 'interactive_card',
          'degraded_mode' => degraded
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/data-collector-cards',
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
