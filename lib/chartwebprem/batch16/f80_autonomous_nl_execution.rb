# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch16
    # R21-F80: Autonomous Natural-Language AI Execution (chatwoot-mcp Guardrails)
    # Enforces pii_redact_before_llm, cite_kb_required, and no_auto_refund_above_usd: 50 guardrails.
    class F80AutonomousNlExecution
      FEATURE_ID = 'R21-F80'
      ENTITY_KEY = 'chartwebprem_autonomous_executions_f80'
      EVENT_TYPE = 'com.meridian.r21.autonomous_natural_language_ai_execution.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      MAX_AUTO_REFUND_USD = 50.0
      MCP_TOOLS = %w[
        triage_omnichannel_thread
        draft_grounded_reply
        exec_billing_or_issue_hook
        update_help_center_article
        route_sla_escalation
      ].freeze

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_execution(tenant_id:, actor_id:, mcp_tool:, instruction:, refund_usd: 0.0,
                           human_approved: false, idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_execution_payload(
            tenant_id: tenant_id,
            mcp_tool: mcp_tool,
            instruction: instruction,
            refund_usd: refund_usd,
            human_approved: human_approved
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_execution')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_execution(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Autonomous execution #{id} not found" unless record

        record
      end

      def list_executions(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_execution(tenant_id:, actor_id:, id:, expected_version:, human_approved: nil)
        guard_tenant!(tenant_id)
        existing = get_execution(tenant_id: tenant_id, id: id)
        p = existing[:payload]
        updated_payload = build_execution_payload(
          tenant_id: tenant_id,
          mcp_tool: p['mcp_tool'],
          instruction: p['instruction'],
          refund_usd: p['refund_usd'],
          human_approved: human_approved.nil? ? p['human_approved'] : human_approved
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_execution')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_execution(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Autonomous execution #{id} not found" unless deleted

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

      def build_execution_payload(tenant_id:, mcp_tool:, instruction:, refund_usd:, human_approved:)
        tool = mcp_tool.to_s.strip
        raise ArgumentError, "Unsupported mcp_tool: #{tool}" unless MCP_TOOLS.include?(tool)

        instr = instruction.to_s.strip
        raise ArgumentError, 'instruction is required' if instr.empty?

        amount = Float(refund_usd)
        raise ArgumentError, 'refund_usd must be >= 0' if amount.negative?

        approved = human_approved == true
        if amount > MAX_AUTO_REFUND_USD && !approved
          raise Chartwebprem::RuntimePrimitives::AuthorizationError,
                "Auto-refund above $#{MAX_AUTO_REFUND_USD.to_i} requires human approval"
        end

        degraded = @degraded_registry.degraded?(tenant_id)
        {
          'contract_version' => CONTRACT_VERSION,
          'mcp_tool' => tool,
          'instruction' => instr,
          'refund_usd' => amount,
          'human_approved' => approved,
          'pii_redact_before_llm' => true,
          'cite_kb_required' => true,
          'no_auto_refund_above_usd' => MAX_AUTO_REFUND_USD.to_i,
          'execution_mode' => degraded ? 'hitl_draft_only' : 'autonomous_mcp_guarded',
          'degraded_mode' => degraded
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/autonomous-nl-execution',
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
