# frozen_string_literal: true

require 'json'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch7
    # R21-F33: Full i18n, RTL & Regional Compliance Pack
    # Balanced ICU message validation, automatic RTL/LTR direction detection,
    # bundle size budget enforcement, canonical SHA-256 integrity hashing,
    # and per-tenant degraded-mode fallback to en-US.
    class F33I18nCompliance
      FEATURE_ID = 'R21-F33'
      ENTITY_KEY = 'chartwebprem_i18n_override_bundles_f33'
      EVENT_TYPE = 'com.meridian.r21.full_i18n_rtl_regional_compliance_pack.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      RTL_PREFIXES = %w[ar he fa ur].freeze
      MAX_BUNDLE_BYTES = 15_360
      DEFAULT_LOCALE = 'en-US'
      LOCALE_RE = /\A[a-z]{2,3}(?:-[A-Za-z0-9]{2,8})*\z/

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_bundle(tenant_id:, actor_id:, locale:, messages:, region_policy: nil, idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_bundle_payload(
            tenant_id: tenant_id,
            locale: locale,
            messages: messages,
            region_policy: region_policy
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
          operation: 'create_bundle'
        )
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_bundle(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Bundle #{id} not found" unless record

        record
      end

      def list_bundles(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_bundle(tenant_id:, actor_id:, id:, expected_version:, locale: nil, messages: nil, region_policy: nil)
        guard_tenant!(tenant_id)
        existing = get_bundle(tenant_id: tenant_id, id: id)
        next_locale = locale.nil? ? existing[:payload]['locale'] : locale
        next_messages = messages.nil? ? existing[:payload]['messages'] : messages
        next_policy = region_policy.nil? ? existing[:payload]['region_policy'] : region_policy

        updated_payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_bundle_payload(
            tenant_id: tenant_id,
            locale: next_locale,
            messages: next_messages,
            region_policy: next_policy
          )
        end

        updated = @repo.update_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          id: id,
          expected_version: expected_version,
          payload: updated_payload
        )
        @repo.record_usage(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          actor_id: actor_id,
          units: 1,
          operation: 'update_bundle'
        )
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_bundle(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Bundle #{id} not found" unless deleted

        { deleted: true, id: id.to_s, feature_id: FEATURE_ID }
      end

      def total_usage(tenant_id:)
        @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
      end

      def validate_icu_messages!(messages)
        raise ArgumentError, 'messages must be a non-empty Hash' unless messages.is_a?(Hash) && !messages.empty?

        messages.each do |key, value|
          raise ArgumentError, 'message key cannot be empty' if key.to_s.strip.empty?
          raise ArgumentError, "message value for #{key} must be a String" unless value.is_a?(String)

          validate_balanced_braces!(key, value)
        end

        true
      end

      private

      def guard_tenant!(tenant_id)
        raise Chartwebprem::RuntimePrimitives::RateLimitError, 'Rate limit exceeded' unless @rate_limiter.allow?(tenant_id)
        raise Chartwebprem::RuntimePrimitives::CircuitOpenError, 'Circuit breaker open' if @circuit_breaker.open?(tenant_id)
      end

      def build_bundle_payload(tenant_id:, locale:, messages:, region_policy:)
        clean_locale = normalize_locale!(locale)
        validate_icu_messages!(messages)
        canonical_messages = canonicalize_messages(messages)
        serialized = JSON.generate(canonical_messages)
        if serialized.bytesize > MAX_BUNDLE_BYTES
          raise ArgumentError, "Bundle exceeds MAX_BUNDLE_BYTES (#{serialized.bytesize} > #{MAX_BUNDLE_BYTES})"
        end

        degraded = @degraded_registry.degraded?(tenant_id)
        effective_locale = degraded ? DEFAULT_LOCALE : clean_locale
        direction = detect_direction(effective_locale)

        {
          'contract_version' => CONTRACT_VERSION,
          'locale' => clean_locale,
          'effective_locale' => effective_locale,
          'direction' => direction,
          'bundle_bytes' => serialized.bytesize,
          'bundle_sha256' => Chartwebprem::RuntimePrimitives.sha256_hex(serialized),
          'messages' => canonical_messages,
          'region_policy' => region_policy.is_a?(Hash) ? region_policy : {},
          'degraded_mode' => degraded
        }
      end

      def normalize_locale!(locale)
        clean = locale.to_s.strip.tr('_', '-')
        raise ArgumentError, "Invalid locale: #{locale}" unless LOCALE_RE.match?(clean)

        parts = clean.split('-')
        parts[0] = parts[0].downcase
        parts[1] = parts[1].upcase if parts.length > 1 && parts[1].length == 2
        parts.join('-')
      end

      def detect_direction(locale)
        normalized = locale.to_s.downcase
        rtl = RTL_PREFIXES.any? { |prefix| normalized == prefix || normalized.start_with?("#{prefix}-", "#{prefix}_") }
        rtl ? 'rtl' : 'ltr'
      end

      def canonicalize_messages(messages)
        messages.transform_keys(&:to_s).sort.to_h
      end

      def validate_balanced_braces!(key, value)
        depth = 0
        value.each_char do |char|
          if char == '{'
            depth += 1
          elsif char == '}'
            depth -= 1
            raise ArgumentError, "Unbalanced ICU braces in message #{key}" if depth.negative?
          end
        end

        raise ArgumentError, "Unbalanced ICU braces in message #{key}" unless depth.zero?
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/i18n-compliance',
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
