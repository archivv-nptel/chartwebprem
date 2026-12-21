# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch7
    # R21-F35: Self-Optimizing Autonomous Domain Agent v2
    # Bounded ReAct/plan-execute state graph validated via Kahn's topological sort,
    # degraded-mode dry-run enforcement, optimistic locking, immutable usage ledger, and CloudEvents 1.0.
    class F35AutonomousAgent
      FEATURE_ID = 'R21-F35'
      ENTITY_KEY = 'chartwebprem_autonomous_agent_runs_f35'
      EVENT_TYPE = 'com.meridian.r21.self_optimizing_autonomous_domain_agent_v2.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      MAX_STEPS = 12
      ALLOWED_EXECUTION_MODES = %w[autonomous dry_run_plan_only supervised].freeze

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      # Bounded Kahn's topological sort for plan-execute DAG validation.
      # Raises ArgumentError on empty steps, steps.length > MAX_STEPS, unknown edge node, or any cycle.
      def validate_plan_dag!(steps:, edges:)
        node_ids = normalize_step_ids(steps)
        raise ArgumentError, 'steps cannot be empty' if node_ids.empty?
        raise ArgumentError, "steps length #{node_ids.length} exceeds MAX_STEPS (#{MAX_STEPS})" if node_ids.length > MAX_STEPS

        adj = node_ids.each_with_object({}) { |id, h| h[id] = [] }
        in_deg = node_ids.each_with_object({}) { |id, h| h[id] = 0 }

        Array(edges).each do |edge|
          from, to = extract_edge_endpoints(edge)
          raise ArgumentError, "Unknown DAG node in edge #{from}->#{to}" unless adj.key?(from) && adj.key?(to)

          adj[from] << to
          in_deg[to] += 1
        end

        queue = in_deg.select { |_k, v| v.zero? }.keys.sort
        order = []
        until queue.empty?
          curr = queue.shift
          order << curr
          adj[curr].each do |nxt|
            in_deg[nxt] -= 1
            if in_deg[nxt].zero?
              queue << nxt
              queue.sort!
            end
          end
        end

        raise ArgumentError, 'Cycle detected in agent plan DAG' unless order.length == node_ids.length

        order
      end

      def create_run(tenant_id:, actor_id:, goal:, steps:, edges: [], execution_mode: 'autonomous', idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_run_payload(
            tenant_id: tenant_id,
            goal: goal,
            steps: steps,
            edges: edges,
            execution_mode: execution_mode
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
          operation: 'create_run'
        )
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_run(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Run #{id} not found" unless record

        record
      end

      def list_runs(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_run(tenant_id:, actor_id:, id:, expected_version:, execution_mode: nil, status: nil, steps: nil, edges: nil)
        guard_tenant!(tenant_id)
        existing = get_run(tenant_id: tenant_id, id: id)
        existing_payload = existing[:payload]

        next_steps = steps.nil? ? existing_payload.fetch('steps') : Array(steps)
        next_edges = edges.nil? ? existing_payload.fetch('edges', []) : Array(edges)
        execution_order = validate_plan_dag!(steps: next_steps, edges: next_edges)

        degraded = @degraded_registry.degraded?(tenant_id)
        requested_mode = execution_mode.nil? ? existing_payload.fetch('execution_mode', 'autonomous') : execution_mode
        mode = degraded ? 'dry_run_plan_only' : validate_execution_mode!(requested_mode)
        next_status = status.nil? ? existing_payload.fetch('run_status', 'planned') : status.to_s.strip
        raise ArgumentError, 'status cannot be empty' if next_status.empty?

        updated_payload = existing_payload.merge(
          'steps' => normalize_step_ids(next_steps),
          'edges' => normalize_edges(next_edges),
          'execution_order' => execution_order,
          'execution_mode' => mode,
          'degraded_mode' => degraded,
          'run_status' => next_status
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
          operation: 'update_run'
        )
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      # Deletes run state without refunding previously recorded usage ledger entries.
      def delete_run(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Run #{id} not found" unless deleted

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

      def build_run_payload(tenant_id:, goal:, steps:, edges:, execution_mode:)
        clean_goal = goal.to_s.strip
        raise ArgumentError, 'goal is required' if clean_goal.empty?

        execution_order = validate_plan_dag!(steps: steps, edges: edges)
        degraded = @degraded_registry.degraded?(tenant_id)
        mode = degraded ? 'dry_run_plan_only' : validate_execution_mode!(execution_mode)

        {
          'contract_version' => CONTRACT_VERSION,
          'goal_sha256' => Chartwebprem::RuntimePrimitives.sha256_hex(clean_goal),
          'goal' => clean_goal,
          'steps' => normalize_step_ids(steps),
          'edges' => normalize_edges(edges),
          'execution_order' => execution_order,
          'execution_mode' => mode,
          'degraded_mode' => degraded,
          'run_status' => degraded ? 'dry_run_plan_only' : 'planned'
        }
      end

      def normalize_step_ids(steps)
        Array(steps).map do |step|
          raw = step.is_a?(Hash) ? (step[:id] || step['id']) : step
          clean = raw.to_s.strip
          raise ArgumentError, 'step id cannot be empty' if clean.empty?

          clean
        end.uniq
      end

      def normalize_edges(edges)
        Array(edges).map do |edge|
          from, to = extract_edge_endpoints(edge)
          { 'from' => from, 'to' => to }
        end
      end

      def extract_edge_endpoints(edge)
        if edge.is_a?(Array)
          [edge[0].to_s.strip, edge[1].to_s.strip]
        elsif edge.is_a?(Hash)
          [(edge[:from] || edge['from']).to_s.strip, (edge[:to] || edge['to']).to_s.strip]
        else
          raise ArgumentError, "Invalid edge format: #{edge.inspect}"
        end
      end

      def validate_execution_mode!(mode)
        clean = mode.to_s.strip.downcase
        raise ArgumentError, "Unsupported execution_mode: #{mode}" unless ALLOWED_EXECUTION_MODES.include?(clean)

        clean
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/autonomous-agent',
          subject: record[:id],
          tenant_id: record[:tenant_id],
          data: {
            action: action,
            version: record[:version],
            entity_key: ENTITY_KEY,
            execution_mode: record[:payload]['execution_mode'],
            degraded_mode: record[:payload]['degraded_mode']
          }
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
