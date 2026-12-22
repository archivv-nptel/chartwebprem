# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module RuntimePrimitives
    AuthorizationError = Class.new(ForbiddenError) unless const_defined?(:AuthorizationError, false)
  end

  module Batch15
    # R21-F73: Production Support MCP Server for External AI Agents
    # Zero per-action fee MCP tool bindings with R22 scope enforcement, per-key RPM caps, and degraded-mode fallback.
    class F73SupportMcpServer
      FEATURE_ID = 'R21-F73'
      ENTITY_KEY = 'chartwebprem_mcp_tools_f73'
      EVENT_TYPE = 'com.meridian.r21.production_support_mcp_server_for_external_ai_agents.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      ALLOWED_SCOPES = %w[tickets:read tickets:write kb:read macros:execute].freeze

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_tool_binding(tenant_id:, actor_id:, tool_name:, r22_scope:, per_key_rpm_cap: 60, idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_binding_payload(
            tenant_id: tenant_id,
            tool_name: tool_name,
            r22_scope: r22_scope,
            per_key_rpm_cap: per_key_rpm_cap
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_tool_binding')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_tool_binding(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "MCP tool binding #{id} not found" unless record

        record
      end

      def list_tool_bindings(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_tool_binding(tenant_id:, actor_id:, id:, expected_version:, r22_scope: nil, per_key_rpm_cap: nil)
        guard_tenant!(tenant_id)
        existing = get_tool_binding(tenant_id: tenant_id, id: id)
        p = existing[:payload]
        updated_payload = build_binding_payload(
          tenant_id: tenant_id,
          tool_name: p['tool_name'],
          r22_scope: r22_scope.nil? ? p['r22_scope'] : r22_scope,
          per_key_rpm_cap: per_key_rpm_cap.nil? ? p['per_key_rpm_cap'] : per_key_rpm_cap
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_tool_binding')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_tool_binding(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "MCP tool binding #{id} not found" unless deleted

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

      def build_binding_payload(tenant_id:, tool_name:, r22_scope:, per_key_rpm_cap:)
        normalized_name = tool_name.to_s.strip
        raise ArgumentError, 'tool_name is required' if normalized_name.empty?

        normalized_scope = r22_scope.to_s.strip
        unless ALLOWED_SCOPES.include?(normalized_scope)
          raise Chartwebprem::RuntimePrimitives::AuthorizationError, "Unauthorized r22_scope: #{normalized_scope}"
        end

        unless per_key_rpm_cap.is_a?(Integer) && per_key_rpm_cap >= 1
          raise ArgumentError, 'per_key_rpm_cap must be an Integer >= 1'
        end

        degraded = @degraded_registry.degraded?(tenant_id)
        mcp_mode = degraded ? 'read_only_mcp_tools' : 'full_r22_scoped_mcp'

        {
          'contract_version' => CONTRACT_VERSION,
          'tool_name' => normalized_name,
          'r22_scope' => normalized_scope,
          'per_key_rpm_cap' => per_key_rpm_cap,
          'per_action_fee_cents' => 0,
          'mcp_mode' => mcp_mode,
          'degraded_mode' => degraded
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/support-mcp-server',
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
