# frozen_string_literal: true

require 'digest'
require 'json'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch9
    # R21-F41: Deterministic MCP Action-Procedure Engine
    # Tool-calling FSM with spend/action cap gating (approval_required above cap),
    # SHA-256 procedure digest, and degraded-mode dry_run_only execution.
    class F41McpActionEngine
      FEATURE_ID = 'R21-F41'
      ENTITY_KEY = 'chartwebprem_mcp_action_procedures_f41'
      EVENT_TYPE = 'com.meridian.r21.deterministic_mcp_action_procedure_engine.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      ALLOWED_TOOLS = %w[refund_order reset_password cancel_subscription issue_credit update_shipping].freeze

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_procedure(tenant_id:, actor_id:, procedure_name:, tool_name:, amount_cents: 0,
                           spend_cap_cents: 5000, params_json: {}, idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_procedure_payload(
            tenant_id: tenant_id,
            procedure_name: procedure_name,
            tool_name: tool_name,
            amount_cents: amount_cents,
            spend_cap_cents: spend_cap_cents,
            params_json: params_json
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_procedure')
        build_envelope(record: record, latency_ms: latency_ms, action: 'executed')
      end

      def get_procedure(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Procedure #{id} not found" unless record

        record
      end

      def list_procedures(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_procedure(tenant_id:, actor_id:, id:, expected_version:, amount_cents: nil, spend_cap_cents: nil)
        guard_tenant!(tenant_id)
        existing = get_procedure(tenant_id: tenant_id, id: id)
        p = existing[:payload]
        updated_payload = build_procedure_payload(
          tenant_id: tenant_id,
          procedure_name: p['procedure_name'],
          tool_name: p['tool_name'],
          amount_cents: amount_cents.nil? ? p['amount_cents'] : amount_cents,
          spend_cap_cents: spend_cap_cents.nil? ? p['spend_cap_cents'] : spend_cap_cents,
          params_json: p['params_json']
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_procedure')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_procedure(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Procedure #{id} not found" unless deleted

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

      def build_procedure_payload(tenant_id:, procedure_name:, tool_name:, amount_cents:, spend_cap_cents:, params_json:)
        name = procedure_name.to_s.strip
        raise ArgumentError, 'procedure_name is required' if name.empty?

        tool = tool_name.to_s.strip
        raise ArgumentError, "Unsupported MCP tool: #{tool_name}" unless ALLOWED_TOOLS.include?(tool)

        amt = Integer(amount_cents)
        cap = Integer(spend_cap_cents)
        raise ArgumentError, 'amount_cents and spend_cap_cents must be >= 0' if amt.negative? || cap.negative?

        degraded = @degraded_registry.degraded?(tenant_id)
        fsm_state = if degraded
                      'dry_run_only'
                    elsif amt > cap
                      'approval_required'
                    else
                      'executed'
                    end

        canonical = JSON.generate({ procedure_name: name, tool_name: tool, amount_cents: amt, params_json: params_json || {} })
        {
          'contract_version' => CONTRACT_VERSION,
          'procedure_name' => name,
          'tool_name' => tool,
          'amount_cents' => amt,
          'spend_cap_cents' => cap,
          'params_json' => params_json || {},
          'fsm_state' => fsm_state,
          'procedure_sha256' => Digest::SHA256.hexdigest(canonical),
          'degraded_mode' => degraded
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/mcp-action-engine',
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
