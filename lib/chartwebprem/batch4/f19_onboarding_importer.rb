# frozen_string_literal: true

require 'json'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch4
    # R21-F19: Zero-Friction Importer & Interactive Templates
    # Progressive disclosure onboarding state machine with Kahn DAG step validation,
    # interactive template catalog, dry-run deduplicating importer, and degraded static fallback.
    class F19OnboardingImporter
      FEATURE_ID = 'R21-F19'
      ENTITY_KEY = 'chartwebprem_onboarding_progress_f19'
      EVENT_TYPE = 'com.meridian.r21.zero_friction_importer_interactive_templates.v1'
      STAGES = %w[welcome template_selected data_validated imported live].freeze
      STATIC_FALLBACK_TEMPLATE = 'saas_support'

      TEMPLATE_CATALOG = {
        'saas_support' => {
          'key' => 'saas_support',
          'label' => 'SaaS Support Desk',
          'description' => 'Default SaaS support queues, SLA tiers, and ticket triage fields.',
          'required_fields' => %w[email name],
          'default_stages' => STAGES
        }.freeze,
        'ecommerce_helpdesk' => {
          'key' => 'ecommerce_helpdesk',
          'label' => 'E-Commerce Helpdesk',
          'description' => 'Order status, returns, and fulfillment escalation templates.',
          'required_fields' => %w[email name],
          'default_stages' => STAGES
        }.freeze,
        'b2b_enterprise' => {
          'key' => 'b2b_enterprise',
          'label' => 'B2B Enterprise',
          'description' => 'Account-tiered routing, security reviews, and executive escalations.',
          'required_fields' => %w[email name],
          'default_stages' => STAGES
        }.freeze
      }.freeze

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def template_catalog(tenant_id: nil)
        degraded = tenant_id ? @degraded_registry.degraded?(tenant_id) : false
        if degraded
          return {
            'degraded_mode' => true,
            'source' => 'static_fallback',
            'templates' => { STATIC_FALLBACK_TEMPLATE => TEMPLATE_CATALOG.fetch(STATIC_FALLBACK_TEMPLATE) }
          }
        end

        {
          'degraded_mode' => false,
          'source' => 'interactive_catalog',
          'templates' => TEMPLATE_CATALOG
        }
      end

      def dry_run_import(rows:)
        seen_emails = {}
        valid_count = 0
        invalid_count = 0
        duplicate_count = 0
        errors = []

        normalized_rows = Array(rows).each_with_index.map do |raw_row, idx|
          row = raw_row.is_a?(Hash) ? raw_row.transform_keys(&:to_s) : {}
          email = row['email'].to_s.strip.downcase
          name = row['name'].to_s.strip

          if email.empty? || name.empty?
            invalid_count += 1
            errors << { 'row_index' => idx, 'reason' => 'missing_required_fields' }
          elsif seen_emails.key?(email)
            duplicate_count += 1
          else
            seen_emails[email] = true
            valid_count += 1
          end

          { 'email' => email, 'name' => name }
        end

        summary = {
          'total_count' => normalized_rows.length,
          'valid_count' => valid_count,
          'invalid_count' => invalid_count,
          'duplicate_count' => duplicate_count,
          'errors' => errors
        }
        summary['batch_sha256'] = Chartwebprem::RuntimePrimitives.sha256_hex(JSON.generate(normalized_rows))
        summary
      end

      def create_onboarding(tenant_id:, actor_id:, workspace_name:, template_key: 'saas_support',
                            stage: 'welcome', rows: [], custom_graph: nil, idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_onboarding_payload(
            tenant_id: tenant_id,
            workspace_name: workspace_name,
            template_key: template_key,
            stage: stage,
            rows: rows,
            custom_graph: custom_graph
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
          operation: 'create_onboarding'
        )
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_onboarding(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Onboarding #{id} not found" unless record

        record
      end

      def list_onboardings(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_onboarding(tenant_id:, actor_id:, id:, expected_version:,
                            template_key: nil, rows: nil, custom_graph: nil)
        guard_tenant!(tenant_id)
        existing = get_onboarding(tenant_id: tenant_id, id: id)
        old = existing[:payload]
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_onboarding_payload(
            tenant_id: tenant_id,
            workspace_name: old['workspace_name'],
            template_key: template_key || old['template_key'],
            stage: old['stage'],
            rows: rows.nil? ? [] : rows,
            custom_graph: custom_graph || old['custom_graph'],
            previous_import: rows.nil? ? old['import_summary'] : nil
          )
        end

        updated = @repo.update_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          id: id,
          expected_version: expected_version,
          payload: payload
        )
        @repo.record_usage(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          actor_id: actor_id,
          units: 1,
          operation: 'update_onboarding'
        )
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def advance_stage(tenant_id:, actor_id:, id:, expected_version:, target_stage:)
        guard_tenant!(tenant_id)
        existing = get_onboarding(tenant_id: tenant_id, id: id)
        old = existing[:payload]
        current_stage = old['stage'].to_s
        next_stage = target_stage.to_s
        validate_monotonic_stage!(current_stage, next_stage)

        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          history = Array(old['stage_history']) + [next_stage]
          body = old.merge('stage' => next_stage, 'stage_history' => history)
          body.delete('state_sha256')
          body['state_sha256'] = Chartwebprem::RuntimePrimitives.sha256_hex(JSON.generate(body))
          body
        end

        updated = @repo.update_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          id: id,
          expected_version: expected_version,
          payload: payload
        )
        @repo.record_usage(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          actor_id: actor_id,
          units: 1,
          operation: 'advance_stage'
        )
        build_envelope(record: updated, latency_ms: latency_ms, action: 'stage_advanced')
      end

      def delete_onboarding(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Onboarding #{id} not found" unless deleted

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

      def build_onboarding_payload(tenant_id:, workspace_name:, template_key:, stage:, rows:,
                                   custom_graph:, previous_import: nil)
        clean_name = workspace_name.to_s.strip
        raise ArgumentError, 'workspace_name is required' if clean_name.empty?

        stage_str = stage.to_s
        raise ArgumentError, "Invalid onboarding stage: #{stage_str}" unless STAGES.include?(stage_str)

        degraded = @degraded_registry.degraded?(tenant_id)
        requested_key = template_key.to_s
        unless TEMPLATE_CATALOG.key?(requested_key)
          raise ArgumentError, "Unknown template_key: #{requested_key}"
        end

        resolved_key = degraded ? STATIC_FALLBACK_TEMPLATE : requested_key
        template_source = degraded ? 'static_fallback' : 'interactive_catalog'
        topo_order = validate_custom_graph!(custom_graph)
        import_summary = previous_import || dry_run_import(rows: rows)

        body = {
          'workspace_name' => clean_name,
          'template_key' => resolved_key,
          'requested_template_key' => requested_key,
          'template_source' => template_source,
          'degraded_mode' => degraded,
          'template' => TEMPLATE_CATALOG.fetch(resolved_key),
          'stage' => stage_str,
          'stage_history' => [stage_str],
          'step_order' => topo_order,
          'custom_graph' => custom_graph,
          'import_summary' => import_summary
        }
        body['state_sha256'] = Chartwebprem::RuntimePrimitives.sha256_hex(JSON.generate(body))
        body
      end

      def validate_custom_graph!(custom_graph)
        return STAGES if custom_graph.nil?

        graph = custom_graph.is_a?(Hash) ? custom_graph.transform_keys(&:to_s) : {}
        nodes = graph['nodes']
        edges = graph['edges']
        Chartwebprem::RuntimePrimitives.validate_dag!(nodes: nodes, edges: edges)
      rescue Chartwebprem::RuntimePrimitives::ValidationError => e
        raise ArgumentError, e.message
      end

      def validate_monotonic_stage!(current_stage, target_stage)
        raise ArgumentError, "Invalid onboarding stage: #{target_stage}" unless STAGES.include?(target_stage)

        current_idx = STAGES.index(current_stage)
        target_idx = STAGES.index(target_stage)
        return if target_idx > current_idx

        raise ArgumentError, "Stage must advance monotonically: #{current_stage} -> #{target_stage}"
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/onboarding-importer',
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
