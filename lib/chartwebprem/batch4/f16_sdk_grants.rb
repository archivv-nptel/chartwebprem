# frozen_string_literal: true

require 'json'
require 'securerandom'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch4
    # R21-F16: Frozen v1.0 OpenAPI/gRPC & Typed Client SDKs
    # Schema-first frozen v1.0 SDK manifest generator (TypeScript, Ruby, Python) +
    # SHA-256 hashed scoped API key grants (raw token returned once on creation, never persisted).
    class F16SdkGrants
      FEATURE_ID = 'R21-F16'
      ENTITY_KEY = 'chartwebprem_api_key_grants_f16'
      EVENT_TYPE = 'com.meridian.r21.frozen_v1_0_openapi_grpc_typed_client_sdks.v1'
      FROZEN_SPEC_VERSION = '1.0.0'
      ALLOWED_TARGETS = %w[typescript ruby python go].freeze
      ALLOWED_SCOPES = %w[read:conversations write:conversations read:analytics admin:sdk].freeze

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_grant(tenant_id:, actor_id:, name:, scopes:, sdk_targets: %w[typescript ruby], idempotency_key: nil)
        guard_tenant!(tenant_id)
        issued_token = nil
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          issued_token = "cwp_v1_#{SecureRandom.hex(24)}"
          build_grant_payload(
            tenant_id: tenant_id,
            name: name,
            scopes: scopes,
            sdk_targets: sdk_targets,
            raw_token: issued_token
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_grant')
        envelope = build_envelope(record: record, latency_ms: latency_ms, action: 'created')
        envelope[:issued_token_once] = issued_token if record[:version] == 1
        envelope
      end

      def get_grant(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "API grant #{id} not found" unless record

        record
      end

      def list_grants(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_grant(tenant_id:, actor_id:, id:, expected_version:, scopes:, sdk_targets: nil, status: 'active')
        guard_tenant!(tenant_id)
        existing = get_grant(tenant_id: tenant_id, id: id)
        old = existing[:payload]
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          clean_scopes = validate_scopes!(scopes)
          targets = validate_targets!(sdk_targets || old['sdk_targets'])
          updated_body = old.merge(
            'scopes' => clean_scopes,
            'sdk_targets' => targets,
            'sdk_manifests' => build_sdk_manifests(targets),
            'degraded_mode' => @degraded_registry.degraded?(tenant_id)
          )
          updated_body['contract_sha256'] = Chartwebprem::RuntimePrimitives.sha256_hex(JSON.generate(updated_body.except('contract_sha256')))
          updated_body
        end

        updated = @repo.update_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          id: id,
          expected_version: expected_version,
          payload: payload,
          status: status
        )
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_grant')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_grant(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "API grant #{id} not found" unless deleted

        { deleted: true, id: id.to_s, feature_id: FEATURE_ID }
      end

      def verify_grant_token(tenant_id:, id:, raw_token:)
        record = get_grant(tenant_id: tenant_id, id: id)
        return false unless record[:status] == 'active'

        candidate_hash = Chartwebprem::RuntimePrimitives.sha256_hex(raw_token.to_s)
        Chartwebprem::AuthGuard.secure_compare(record[:payload]['token_sha256'].to_s, candidate_hash)
      end

      def total_usage(tenant_id:)
        @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
      end

      private

      def guard_tenant!(tenant_id)
        raise Chartwebprem::RuntimePrimitives::RateLimitError, 'Rate limit exceeded' unless @rate_limiter.allow?(tenant_id)
        raise Chartwebprem::RuntimePrimitives::CircuitOpenError, 'Circuit breaker open' if @circuit_breaker.open?(tenant_id)
      end

      def build_grant_payload(tenant_id:, name:, scopes:, sdk_targets:, raw_token:)
        clean_name = name.to_s.strip
        raise ArgumentError, 'name is required' if clean_name.empty?

        clean_scopes = validate_scopes!(scopes)
        targets = validate_targets!(sdk_targets)
        body = {
          'name' => clean_name,
          'frozen_spec_version' => FROZEN_SPEC_VERSION,
          'scopes' => clean_scopes,
          'sdk_targets' => targets,
          'token_prefix' => raw_token[0, 12],
          'token_sha256' => Chartwebprem::RuntimePrimitives.sha256_hex(raw_token),
          'degraded_mode' => @degraded_registry.degraded?(tenant_id),
          'sdk_manifests' => build_sdk_manifests(targets)
        }
        body['contract_sha256'] = Chartwebprem::RuntimePrimitives.sha256_hex(JSON.generate(body))
        body
      end

      def validate_scopes!(scopes)
        list = Array(scopes).map(&:to_s).uniq
        raise ArgumentError, 'at least one scope is required' if list.empty?

        invalid = list - ALLOWED_SCOPES
        raise ArgumentError, "Unsupported scopes: #{invalid.join(', ')}" unless invalid.empty?

        list
      end

      def validate_targets!(targets)
        list = Array(targets).map(&:to_s).uniq
        raise ArgumentError, 'at least one sdk_target is required' if list.empty?

        invalid = list - ALLOWED_TARGETS
        raise ArgumentError, "Unsupported sdk_targets: #{invalid.join(', ')}" unless invalid.empty?

        list
      end

      def build_sdk_manifests(targets)
        targets.each_with_object({}) do |lang, acc|
          acc[lang] = {
            'package' => "chartwebprem-sdk-#{lang}",
            'version' => FROZEN_SPEC_VERSION,
            'openapi_frozen' => true,
            'grpc_proto' => 'meridian.chartwebprem.v1'
          }
        end
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/sdk-grants',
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
