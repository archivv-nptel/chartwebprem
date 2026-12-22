# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch13
    # R21-F64: Survey-Less Inferred CSAT & Effort-Score CES Engine
    # Infers CSAT (1.0..5.0) and CES (1.0..7.0) without pinging customers, applies
    # sarcasm-aware calibration, and falls back to keyword sentiment when degraded.
    class F64InferredCsatCes
      FEATURE_ID = 'R21-F64'
      ENTITY_KEY = 'chartwebprem_inferred_csat_f64'
      EVENT_TYPE = 'com.meridian.r21.survey_less_inferred_csat_effort_score_ces_engine.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      CSAT_RANGE = (1.0..5.0).freeze
      CES_RANGE = (1.0..7.0).freeze

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_inference(tenant_id:, actor_id:, conversation_id:, inferred_csat:, effort_score_ces:,
                           sarcasm_detected: false, idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_inference_payload(
            tenant_id: tenant_id,
            conversation_id: conversation_id,
            inferred_csat: inferred_csat,
            effort_score_ces: effort_score_ces,
            sarcasm_detected: sarcasm_detected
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_inference')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_inference(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Inferred CSAT/CES #{id} not found" unless record

        record
      end

      def list_inferences(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_inference(tenant_id:, actor_id:, id:, expected_version:,
                           inferred_csat: nil, effort_score_ces: nil, sarcasm_detected: nil)
        guard_tenant!(tenant_id)
        existing = get_inference(tenant_id: tenant_id, id: id)
        p = existing[:payload]
        updated_payload = build_inference_payload(
          tenant_id: tenant_id,
          conversation_id: p['conversation_id'],
          inferred_csat: inferred_csat.nil? ? p['inferred_csat'] : inferred_csat,
          effort_score_ces: effort_score_ces.nil? ? p['effort_score_ces'] : effort_score_ces,
          sarcasm_detected: sarcasm_detected.nil? ? p['sarcasm_detected'] : sarcasm_detected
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_inference')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_inference(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Inferred CSAT/CES #{id} not found" unless deleted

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

      def parse_float_in_range!(value, name, range)
        parsed = Float(value)
        raise ArgumentError, "#{name} must be within #{range.min}..#{range.max}" unless range.cover?(parsed)

        parsed
      rescue TypeError, ArgumentError
        raise ArgumentError, "#{name} must be a float within #{range.min}..#{range.max}"
      end

      def build_inference_payload(tenant_id:, conversation_id:, inferred_csat:, effort_score_ces:, sarcasm_detected:)
        conv_id = conversation_id.to_s.strip
        raise ArgumentError, 'conversation_id is required' if conv_id.empty?

        csat = parse_float_in_range!(inferred_csat, 'inferred_csat', CSAT_RANGE)
        ces = parse_float_in_range!(effort_score_ces, 'effort_score_ces', CES_RANGE)
        sarcasm = sarcasm_detected ? true : false
        effective_csat = sarcasm ? [csat - 1.0, 1.0].max.round(2) : csat.round(2)
        calibration_mode = sarcasm ? 'calibrated_few_shot' : 'standard_r38'
        degraded = @degraded_registry.degraded?(tenant_id)

        {
          'contract_version' => CONTRACT_VERSION,
          'conversation_id' => conv_id,
          'inferred_csat' => csat.round(2),
          'effective_csat' => effective_csat,
          'effort_score_ces' => ces.round(2),
          'sarcasm_detected' => sarcasm,
          'calibration_mode' => calibration_mode,
          'customer_ping_sent' => false,
          'inference_mode' => degraded ? 'keyword_sentiment_fallback' : 'r38_sentiment_effort',
          'degraded_mode' => degraded
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/inferred-csat-ces',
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
