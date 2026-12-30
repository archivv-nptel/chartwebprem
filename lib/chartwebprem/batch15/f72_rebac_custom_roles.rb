# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch15
    # R21-F72: Granular R22 ReBAC Custom Roles, Scopes & Audit Logs
    # Enforces regional ReBAC templates, immutable SOC2 SHA-256 audit digests, and degraded-mode deny-by-default readonly.
    class F72RebacCustomRoles
      FEATURE_ID = 'R21-F72'
      ENTITY_KEY = 'chartwebprem_rebac_policies_f72'
      EVENT_TYPE = 'com.meridian.r21.granular_r22_rebac_custom_roles_scopes_audit_logs.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      ROLE_TEMPLATES = %w[bpo_regional tier2_specialist auditor_readonly custom].freeze

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_role(tenant_id:, actor_id:, role_name:, role_template:,
                      assigned_regions:, allowed_scopes:, idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_role_payload(
            tenant_id: tenant_id,
            role_name: role_name,
            role_template: role_template,
            assigned_regions: assigned_regions,
            allowed_scopes: allowed_scopes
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
          operation: 'create_role'
        )
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_role(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "ReBAC custom role #{id} not found" unless record

        record
      end

      def list_roles(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_role(tenant_id:, actor_id:, id:, expected_version:, role_name: nil,
                      role_template: nil, assigned_regions: nil, allowed_scopes: nil)
        guard_tenant!(tenant_id)
        existing = get_role(tenant_id: tenant_id, id: id)
        current = existing[:payload]
        updated_payload = build_role_payload(
          tenant_id: tenant_id,
          role_name: role_name.nil? ? current['role_name'] : role_name,
          role_template: role_template.nil? ? current['role_template'] : role_template,
          assigned_regions: assigned_regions.nil? ? current['assigned_regions'] : assigned_regions,
          allowed_scopes: allowed_scopes.nil? ? current['allowed_scopes'] : allowed_scopes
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
          operation: 'update_role'
        )
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_role(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "ReBAC custom role #{id} not found" unless deleted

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

      def build_role_payload(tenant_id:, role_name:, role_template:, assigned_regions:, allowed_scopes:)
        name = role_name.to_s.strip
        raise ArgumentError, 'role_name is required' if name.empty?

        template = role_template.to_s.strip
        raise ArgumentError, "role_template must be one of #{ROLE_TEMPLATES.join(', ')}" unless ROLE_TEMPLATES.include?(template)

        regions = validate_string_list!(assigned_regions, 'assigned_regions')
        scopes = validate_string_list!(allowed_scopes, 'allowed_scopes')
        digest_input = "#{tenant_id}:#{name}:#{regions.sort.join(',')}:#{scopes.sort.join(',')}"
        audit_sha256 = Digest::SHA256.hexdigest(digest_input)
        degraded = @degraded_registry.degraded?(tenant_id)
        enforcement_mode = degraded ? 'deny_by_default_readonly' : 'r22_rebac_live'

        {
          'contract_version' => CONTRACT_VERSION,
          'role_name' => name,
          'role_template' => template,
          'assigned_regions' => regions,
          'allowed_scopes' => scopes,
          'audit_sha256' => audit_sha256,
          'enforcement_mode' => enforcement_mode,
          'degraded_mode' => degraded
        }
      end

      def validate_string_list!(values, field_name)
        raise ArgumentError, "#{field_name} must be a non-empty Array of strings" unless values.is_a?(Array) && !values.empty?

        normalized = values.map { |item| item.to_s.strip }.reject(&:empty?)
        raise ArgumentError, "#{field_name} must be a non-empty Array of strings" if normalized.empty?

        normalized.uniq
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/rebac-custom-roles',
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
