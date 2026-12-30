# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module RuntimePrimitives
    class AuthorizationError < StandardError; end unless const_defined?(:AuthorizationError, false)
  end

  module Batch11
    # R21-F55: Zero-Markup Meta WhatsApp Business & Cost Optimizer
    # Enforces opt-in ledger, template placeholder linting, 24h free service
    # window optimization at 0% markup over Meta base rates, and degraded deferral.
    class F55WhatsappCostOptimizer
      FEATURE_ID = 'R21-F55'
      ENTITY_KEY = 'chartwebprem_whatsapp_dispatches_f55'
      EVENT_TYPE = 'com.meridian.r21.zero_markup_meta_whatsapp_business_cost_optimizer.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      META_BASE_RATES_USD = {
        'utility' => 0.015,
        'authentication' => 0.02,
        'marketing' => 0.06
      }.freeze

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_dispatch(tenant_id:, actor_id:, phone_e164:, category:, template_body:,
                          hours_since_customer_msg:, customer_opted_in: false, idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_dispatch_payload(
            tenant_id: tenant_id,
            phone_e164: phone_e164,
            category: category,
            template_body: template_body,
            hours_since_customer_msg: hours_since_customer_msg,
            customer_opted_in: customer_opted_in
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
          operation: 'create_dispatch'
        )
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_dispatch(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "WhatsApp dispatch #{id} not found" unless record

        record
      end

      def list_dispatches(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_dispatch(tenant_id:, actor_id:, id:, expected_version:, category: nil,
                          template_body: nil, hours_since_customer_msg: nil, customer_opted_in: nil)
        guard_tenant!(tenant_id)
        existing = get_dispatch(tenant_id: tenant_id, id: id)
        p = existing[:payload]
        updated_payload = build_dispatch_payload(
          tenant_id: tenant_id,
          phone_e164: p['phone_e164'],
          category: category.nil? ? p['category'] : category,
          template_body: template_body.nil? ? p['template_body'] : template_body,
          hours_since_customer_msg: hours_since_customer_msg.nil? ? p['hours_since_customer_msg'] : hours_since_customer_msg,
          customer_opted_in: customer_opted_in.nil? ? p['customer_opted_in'] : customer_opted_in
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
        @repo.record_usage(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          actor_id: actor_id,
          units: 1,
          operation: 'update_dispatch'
        )
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_dispatch(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "WhatsApp dispatch #{id} not found" unless deleted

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

      def build_dispatch_payload(tenant_id:, phone_e164:, category:, template_body:,
                                 hours_since_customer_msg:, customer_opted_in:)
        phone = phone_e164.to_s.strip
        raise ArgumentError, 'phone_e164 is required' if phone.empty?

        cat = category.to_s.strip
        raise ArgumentError, "Unsupported category: #{category}" unless META_BASE_RATES_USD.key?(cat)

        body = template_body.to_s.strip
        raise ArgumentError, 'template_body is required' if body.empty?

        hours = Float(hours_since_customer_msg)
        raise ArgumentError, 'hours_since_customer_msg must be >= 0.0' if hours.negative?

        opted_in = customer_opted_in == true
        unless opted_in
          raise Chartwebprem::RuntimePrimitives::AuthorizationError, 'Customer WhatsApp opt-in required'
        end

        raise ArgumentError, 'Template has malformed placeholders' if body.scan('{{').size != body.scan('}}').size

        if hours <= 24.0
          window_status = 'free_service_window'
          estimated_cost_usd = 0.0
        else
          window_status = 'paid_template'
          estimated_cost_usd = META_BASE_RATES_USD.fetch(cat)
        end

        degraded = @degraded_registry.degraded?(tenant_id)
        dispatch_status = if degraded && window_status == 'paid_template'
                            'deferred_until_free_window'
                          else
                            'dispatched'
                          end

        {
          'contract_version' => CONTRACT_VERSION,
          'phone_e164' => phone,
          'category' => cat,
          'template_body' => body,
          'hours_since_customer_msg' => hours,
          'customer_opted_in' => opted_in,
          'window_status' => window_status,
          'estimated_cost_usd' => estimated_cost_usd,
          'markup_pct' => 0.0,
          'dispatch_status' => dispatch_status,
          'degraded_mode' => degraded
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/whatsapp-cost-optimizer',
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
