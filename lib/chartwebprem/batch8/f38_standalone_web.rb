# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch8
    # R21-F38: Standalone Web Application
    # Manages L1 standalone web shell configurations, validates required core routes
    # and onboarding step subsets, enforces standalone_mode and WCAG AA compliance,
    # and surfaces per-tenant degraded-mode banner state.
    class F38StandaloneWeb
      FEATURE_ID = 'R21-F38'
      ENTITY_KEY = 'chartwebprem_standalone_web_shells_f38'
      EVENT_TYPE = 'com.meridian.r21.standalone_web_application.v1'
      CONTRACT_VERSION = 'contracts.ui.webshell.npm.v1'
      REQUIRED_ROUTES = %w[/inbox /captain /contacts /help-center /reports /settings].freeze
      MANDATORY_ROUTES = %w[/inbox /settings].freeze

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_shell(tenant_id:, actor_id:, workspace_name:, enabled_routes: REQUIRED_ROUTES,
                       onboarding_total_steps: 5, onboarding_completed_steps: 0, idempotency_key: nil)
        guard_tenant!(tenant_id)
        degraded = @degraded_registry.degraded?(tenant_id)

        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_shell_payload(
            workspace_name: workspace_name,
            enabled_routes: enabled_routes,
            onboarding_total_steps: onboarding_total_steps,
            onboarding_completed_steps: onboarding_completed_steps,
            degraded: degraded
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_shell')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_shell(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Web shell #{id} not found" unless record

        record
      end

      def list_shells(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_shell(tenant_id:, actor_id:, id:, expected_version:, workspace_name: nil, enabled_routes: nil,
                       onboarding_total_steps: nil, onboarding_completed_steps: nil)
        guard_tenant!(tenant_id)
        degraded = @degraded_registry.degraded?(tenant_id)
        existing = get_shell(tenant_id: tenant_id, id: id)
        current_payload = existing[:payload]

        updated_payload = build_shell_payload(
          workspace_name: workspace_name.nil? ? current_payload['workspace_name'] : workspace_name,
          enabled_routes: enabled_routes.nil? ? current_payload['enabled_routes'] : enabled_routes,
          onboarding_total_steps: onboarding_total_steps.nil? ? current_payload['onboarding_total_steps'] : onboarding_total_steps,
          onboarding_completed_steps: onboarding_completed_steps.nil? ? current_payload['onboarding_completed_steps'] : onboarding_completed_steps,
          degraded: degraded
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_shell')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_shell(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Web shell #{id} not found" unless deleted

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

      def build_shell_payload(workspace_name:, enabled_routes:, onboarding_total_steps:, onboarding_completed_steps:, degraded:)
        name = workspace_name.to_s.strip
        raise ArgumentError, 'workspace_name is required' if name.empty?

        routes = normalize_and_validate_routes(enabled_routes)
        total_val, completed_val, progress_pct = validate_onboarding(onboarding_total_steps, onboarding_completed_steps)

        {
          'contract_version' => CONTRACT_VERSION,
          'workspace_name' => name,
          'enabled_routes' => routes,
          'onboarding_total_steps' => total_val,
          'onboarding_completed_steps' => completed_val,
          'onboarding_progress_pct' => progress_pct,
          'standalone_mode' => true,
          'wcag_aa_enabled' => true,
          'degraded_mode' => degraded ? true : false,
          'degraded_banner_active' => degraded ? true : false
        }
      end

      def normalize_and_validate_routes(enabled_routes)
        routes = Array(enabled_routes).map { |r| r.to_s.strip }.reject(&:empty?).uniq
        missing = MANDATORY_ROUTES - routes
        raise ArgumentError, "enabled_routes missing required routes: #{missing.join(', ')}" unless missing.empty?

        routes
      end

      def validate_onboarding(total_steps, completed_steps)
        if total_steps.is_a?(Array)
          total_list = total_steps.map { |s| s.to_s.strip }.reject(&:empty?).uniq
          raise ArgumentError, 'onboarding_total_steps must be non-empty' if total_list.empty?

          completed_list = Array(completed_steps).map { |s| s.to_s.strip }.reject(&:empty?).uniq
          invalid = completed_list - total_list
          raise ArgumentError, "onboarding_completed_steps contains unknown steps: #{invalid.join(', ')}" unless invalid.empty?

          pct = ((completed_list.length.to_f / total_list.length) * 100.0).round(2)
          [total_list, completed_list, pct]
        else
          total_count = Integer(total_steps)
          completed_count = Integer(completed_steps)
          raise ArgumentError, 'onboarding_total_steps must be positive' if total_count <= 0

          if completed_count.negative? || completed_count > total_count
            raise ArgumentError, 'onboarding_completed_steps must be a subset of onboarding_total_steps'
          end

          pct = ((completed_count.to_f / total_count) * 100.0).round(2)
          [total_count, completed_count, pct]
        end
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/standalone-web',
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
