# frozen_string_literal: true

require 'json'
require 'openssl'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'
require_relative '../auth_guard'

module Chartwebprem
  module Batch4
    # R21-F20: Stripe/Usage Metering & Self-Serve Billing
    # Manages tenant plan entitlements, windowed usage metering against an immutable ledger,
    # overage calculation, Stripe-style HMAC-SHA256 webhook signature verification, and
    # per-tenant degraded-mode cached entitlement fallback.
    class F20BillingEntitlements
      FEATURE_ID = 'R21-F20'
      ENTITY_KEY = 'chartwebprem_billing_entitlements_f20'
      EVENT_TYPE = 'com.meridian.r21.stripe_usage_metering_self_serve_billing.v1'
      CONTRACT_VERSION = 'contracts.telemetry.otel.v1'
      PLAN_QUOTAS = { 'free' => 1_000, 'pro' => 50_000, 'enterprise' => 1_000_000 }.freeze

      def initialize(repo:, signing_secret_provider: nil, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @signing_secret_provider = signing_secret_provider || -> { ENV['CHARTWEBPREM_SIGNING_SECRET'].to_s }
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_entitlement(tenant_id:, actor_id:, plan_tier:, stripe_customer_id: nil,
                             overage_rate_cents: 1, billing_window: 'monthly', idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_entitlement_payload(
            tenant_id: tenant_id,
            plan_tier: plan_tier,
            stripe_customer_id: stripe_customer_id,
            overage_rate_cents: overage_rate_cents,
            billing_window: billing_window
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
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_entitlement(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Billing entitlement #{id} not found" unless record

        if @degraded_registry.degraded?(tenant_id)
          fallback_payload = record[:payload].merge('degraded_mode' => true, 'fallback_source' => 'cached_entitlement')
          return record.merge(payload: fallback_payload)
        end

        record
      end

      def list_entitlements(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_entitlement(tenant_id:, actor_id:, id:, expected_version:, plan_tier: nil,
                             stripe_customer_id: nil, overage_rate_cents: nil, billing_window: nil)
        guard_tenant!(tenant_id)
        existing = get_entitlement(tenant_id: tenant_id, id: id)
        old = existing[:payload]
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_entitlement_payload(
            tenant_id: tenant_id,
            plan_tier: plan_tier.nil? ? old['plan_tier'] : plan_tier,
            stripe_customer_id: stripe_customer_id.nil? ? old['stripe_customer_id'] : stripe_customer_id,
            overage_rate_cents: overage_rate_cents.nil? ? old['overage_rate_cents'] : overage_rate_cents,
            billing_window: billing_window.nil? ? old['billing_window'] : billing_window
          )
        end

        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_entitlement')
        updated = @repo.update_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          id: id,
          expected_version: expected_version,
          payload: payload
        )
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_entitlement(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Billing entitlement #{id} not found" unless deleted

        { deleted: true, id: id.to_s, feature_id: FEATURE_ID }
      end

      def meter_usage(tenant_id:, actor_id:, id:, units:, operation: 'meter_usage')
        guard_tenant!(tenant_id)
        units_int = units.to_i
        raise ArgumentError, 'units must be positive' unless units_int.positive?

        clean_op = operation.to_s.strip
        raise ArgumentError, 'operation is required' if clean_op.empty?

        entitlement = get_entitlement(tenant_id: tenant_id, id: id)
        ent_payload = entitlement[:payload]
        result, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          entry = @repo.record_usage(
            tenant_id: tenant_id,
            feature_id: FEATURE_ID,
            actor_id: actor_id,
            units: units_int,
            operation: clean_op
          )
          total_units = @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
          quota_units = ent_payload['quota_units'].to_i
          rate_cents = ent_payload['overage_rate_cents'].to_i
          overage_units = [total_units - quota_units, 0].max
          {
            usage_entry: entry,
            total_units: total_units,
            quota_units: quota_units,
            overage_units: overage_units,
            overage_cents: overage_units * rate_cents,
            quota_exceeded: total_units > quota_units,
            degraded_mode: @degraded_registry.degraded?(tenant_id)
          }
        end

        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/billing-entitlements',
          subject: entitlement[:id],
          tenant_id: entitlement[:tenant_id],
          data: {
            action: 'usage_metered',
            entity_key: ENTITY_KEY,
            units: units_int,
            total_units: result[:total_units],
            quota_exceeded: result[:quota_exceeded]
          }
        )
        result.merge(feature_id: FEATURE_ID, entity_key: ENTITY_KEY, entitlement_id: entitlement[:id], event: event, latency_ms: latency_ms)
      end

      def total_usage(tenant_id:)
        @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
      end

      def verify_stripe_signature!(payload:, signature_header:, tolerance_seconds: 300, now: Time.now.utc.to_i)
        secret = validated_signing_secret!
        timestamp, v1_signatures = parse_stripe_signature_header(signature_header)
        if (now.to_i - timestamp).abs > tolerance_seconds.to_i
          raise Chartwebprem::RuntimePrimitives::ValidationError, 'Stripe webhook timestamp outside tolerance'
        end

        expected = OpenSSL::HMAC.hexdigest('SHA256', secret, "#{timestamp}.#{payload}")
        matched = v1_signatures.any? { |sig| Chartwebprem::AuthGuard.secure_compare(sig, expected) }
        raise Chartwebprem::RuntimePrimitives::ValidationError, 'Invalid Stripe webhook signature' unless matched

        { verified: true, timestamp: timestamp }
      end

      private

      def guard_tenant!(tenant_id)
        raise Chartwebprem::RuntimePrimitives::RateLimitError, 'Rate limit exceeded' unless @rate_limiter.allow?(tenant_id)
        raise Chartwebprem::RuntimePrimitives::CircuitOpenError, 'Circuit breaker open' if @circuit_breaker.open?(tenant_id)
      end

      def validated_signing_secret!
        secret = @signing_secret_provider.call.to_s
        raise ArgumentError, 'Signing secret must be at least 32 bytes' if secret.bytesize < 32

        secret
      end

      def parse_stripe_signature_header(header)
        raw = header.to_s.strip
        raise Chartwebprem::RuntimePrimitives::ValidationError, 'Missing Stripe signature header' if raw.empty?

        timestamp = nil
        v1_signatures = []
        raw.split(',').each do |part|
          key, value = part.strip.split('=', 2)
          case key
          when 't'
            timestamp = Integer(value, 10)
          when 'v1'
            v1_signatures << value.to_s unless value.to_s.empty?
          end
        end

        if timestamp.nil? || v1_signatures.empty?
          raise Chartwebprem::RuntimePrimitives::ValidationError, 'Malformed Stripe signature header'
        end

        [timestamp, v1_signatures]
      rescue ArgumentError
        raise Chartwebprem::RuntimePrimitives::ValidationError, 'Malformed Stripe signature header'
      end

      def build_entitlement_payload(tenant_id:, plan_tier:, stripe_customer_id:, overage_rate_cents:, billing_window:)
        tier = plan_tier.to_s.strip.downcase
        raise ArgumentError, "Unsupported plan_tier: #{plan_tier}" unless PLAN_QUOTAS.key?(tier)

        rate_cents = overage_rate_cents.to_i
        raise ArgumentError, 'overage_rate_cents must be non-negative' if rate_cents.negative?

        clean_window = billing_window.to_s.strip
        raise ArgumentError, 'billing_window is required' if clean_window.empty?

        quota = PLAN_QUOTAS.fetch(tier)
        metered = @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
        overage_units = [metered - quota, 0].max
        degraded = @degraded_registry.degraded?(tenant_id)

        body = {
          'contract_version' => CONTRACT_VERSION,
          'plan_tier' => tier,
          'quota_units' => quota,
          'overage_rate_cents' => rate_cents,
          'billing_window' => clean_window,
          'stripe_customer_id' => stripe_customer_id&.to_s,
          'degraded_mode' => degraded,
          'metered_units' => metered,
          'overage_units' => overage_units,
          'overage_cents' => overage_units * rate_cents,
          'quota_exceeded' => metered > quota
        }
        body['entitlement_sha256'] = Chartwebprem::RuntimePrimitives.sha256_hex(JSON.generate(body))
        body
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/billing-entitlements',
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
