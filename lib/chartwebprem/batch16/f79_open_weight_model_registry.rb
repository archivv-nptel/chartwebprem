# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module RuntimePrimitives
    class AuthorizationError < ForbiddenError; end unless const_defined?(:AuthorizationError)
  end

  module Batch16
    # R21-F79: Commercial-Safe Open-Weight AI Model Registry & License Audit
    # Enforces Apache-2.0/MIT commercial-safe weight licenses, role/VRAM bounds, and degraded-mode CPU fallback.
    class F79OpenWeightModelRegistry
      FEATURE_ID = 'R21-F79'
      ENTITY_KEY = 'chartwebprem_model_registry_f79'
      EVENT_TYPE = 'com.meridian.r21.open_weight_ai_model_research_registry.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      ALLOWED_LICENSES = %w[Apache-2.0 MIT].freeze
      ROLES = %w[triage_slm resolution_moe vision_ocr embedding_reranker].freeze

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_model(tenant_id:, actor_id:, model_id:, weight_license:,
                       model_role:, vram_gb:, idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_model_payload(
            tenant_id: tenant_id,
            model_id: model_id,
            weight_license: weight_license,
            model_role: model_role,
            vram_gb: vram_gb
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
          operation: 'create_model'
        )
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_model(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Model registry entry #{id} not found" unless record

        record
      end

      def list_models(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_model(tenant_id:, actor_id:, id:, expected_version:, model_id: nil,
                       weight_license: nil, model_role: nil, vram_gb: nil)
        guard_tenant!(tenant_id)
        existing = get_model(tenant_id: tenant_id, id: id)
        current = existing[:payload]
        updated_payload = build_model_payload(
          tenant_id: tenant_id,
          model_id: model_id.nil? ? current['model_id'] : model_id,
          weight_license: weight_license.nil? ? current['weight_license'] : weight_license,
          model_role: model_role.nil? ? current['model_role'] : model_role,
          vram_gb: vram_gb.nil? ? current['vram_gb'] : vram_gb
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
          operation: 'update_model'
        )
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_model(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Model registry entry #{id} not found" unless deleted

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

      def build_model_payload(tenant_id:, model_id:, weight_license:, model_role:, vram_gb:)
        normalized_id = model_id.to_s.strip
        raise ArgumentError, 'model_id is required' if normalized_id.empty?

        license = weight_license.to_s.strip
        unless ALLOWED_LICENSES.include?(license)
          raise Chartwebprem::RuntimePrimitives::AuthorizationError, 'Non-commercial or unapproved weight license blocked'
        end

        role = model_role.to_s.strip
        raise ArgumentError, "model_role must be one of #{ROLES.join(', ')}" unless ROLES.include?(role)
        raise ArgumentError, 'vram_gb must be an Integer >= 1' unless vram_gb.is_a?(Integer) && vram_gb >= 1

        degraded = @degraded_registry.degraded?(tenant_id)
        serving_mode = degraded ? 'qwen3_4b_cpu_fallback' : 'vllm_fp8_gpu_cluster'
        audit_sha256 = Chartwebprem::RuntimePrimitives.sha256_hex("#{tenant_id}:#{normalized_id}:#{license}:#{role}:#{vram_gb}")

        {
          'contract_version' => CONTRACT_VERSION,
          'model_id' => normalized_id,
          'weight_license' => license,
          'model_role' => role,
          'vram_gb' => vram_gb,
          'commercial_safe' => true,
          'serving_mode' => serving_mode,
          'degraded_mode' => degraded,
          'license_audit_sha256' => audit_sha256
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/open-weight-model-registry',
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
