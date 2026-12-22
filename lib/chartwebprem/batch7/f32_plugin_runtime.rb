# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch7
    # R21-F32: Sandboxed Plugin & Marketplace Hook Runtime
    # Capability allowlist enforcement, canonical SHA-256 manifest hashing,
    # per-tenant degraded-mode sandbox suspension, and CloudEvents 1.0 audit envelopes.
    class F32PluginRuntime
      FEATURE_ID = 'R21-F32'
      ENTITY_KEY = 'chartwebprem_installed_extensions_f32'
      EVENT_TYPE = 'com.meridian.r21.sandboxed_plugin_marketplace_hook_runtime.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      ALLOWED_CAPABILITIES = %w[read_tickets write_notes emit_events ui_widget].freeze
      SLUG_RE = /\A[a-z0-9][a-z0-9._-]{1,63}\z/
      VERSION_RE = /\A\d+\.\d+\.\d+(?:-[a-zA-Z0-9._-]+)?\z/
      HOOK_NAME_RE = /\A[a-z][a-z0-9_.:-]{1,63}\z/

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def install_extension(tenant_id:, actor_id:, slug:, version:, capabilities:, hooks: [], idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_manifest_payload(
            slug: slug,
            version: version,
            capabilities: capabilities,
            hooks: hooks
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
          operation: 'install_extension'
        )
        build_envelope(record: record, latency_ms: latency_ms, action: 'installed')
      end

      def get_extension(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Extension #{id} not found" unless record

        record
      end

      def list_extensions(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_extension(tenant_id:, actor_id:, id:, expected_version:, version: nil, capabilities: nil, hooks: nil, status: nil)
        guard_tenant!(tenant_id)
        existing = get_extension(tenant_id: tenant_id, id: id)
        current_payload = existing[:payload]

        next_version = version.nil? ? current_payload['version'] : validate_version!(version)
        next_caps = capabilities.nil? ? current_payload['capabilities'] : validate_capabilities!(capabilities)
        next_hooks = hooks.nil? ? current_payload['hooks'] : validate_hooks!(hooks)
        next_slug = current_payload['slug']

        updated_payload = build_manifest_payload(
          slug: next_slug,
          version: next_version,
          capabilities: next_caps,
          hooks: next_hooks
        )

        updated, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          @repo.update_state(
            tenant_id: tenant_id,
            feature_id: FEATURE_ID,
            id: id,
            expected_version: expected_version,
            payload: updated_payload,
            status: status
          )
        end
        @repo.record_usage(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          actor_id: actor_id,
          units: 1,
          operation: 'update_extension'
        )
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_extension(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Extension #{id} not found" unless deleted

        { deleted: true, id: id.to_s, feature_id: FEATURE_ID }
      end

      def invoke_hook(tenant_id:, id:, hook_name:, payload: {})
        guard_tenant!(tenant_id)
        record = get_extension(tenant_id: tenant_id, id: id)
        if @degraded_registry.degraded?(tenant_id)
          return { executed: false, degraded_mode: true, reason: 'sandbox_suspended' }
        end

        clean_hook = hook_name.to_s.strip
        declared_hooks = Array(record[:payload]['hooks'])
        unless declared_hooks.include?(clean_hook)
          raise ArgumentError, "Hook '#{clean_hook}' is not declared by extension #{record[:payload]['slug']}"
        end

        exec_digest = Chartwebprem::RuntimePrimitives.sha256_hex(
          tenant_id: tenant_id.to_s,
          extension_id: record[:id],
          plugin_slug: record[:payload]['slug'],
          plugin_version: record[:payload]['version'],
          hook_name: clean_hook,
          payload: payload
        )

        {
          executed: true,
          degraded_mode: false,
          hook_name: clean_hook,
          plugin_slug: record[:payload]['slug'],
          execution_sha256: exec_digest
        }
      end

      def total_usage(tenant_id:)
        @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
      end

      private

      def guard_tenant!(tenant_id)
        raise Chartwebprem::RuntimePrimitives::RateLimitError, 'Rate limit exceeded' unless @rate_limiter.allow?(tenant_id)
        raise Chartwebprem::RuntimePrimitives::CircuitOpenError, 'Circuit breaker open' if @circuit_breaker.open?(tenant_id)
      end

      def build_manifest_payload(slug:, version:, capabilities:, hooks:)
        clean_slug = validate_slug!(slug)
        clean_version = validate_version!(version)
        clean_caps = validate_capabilities!(capabilities)
        clean_hooks = validate_hooks!(hooks)
        manifest_sha256 = compute_manifest_sha256(
          slug: clean_slug,
          version: clean_version,
          capabilities: clean_caps,
          hooks: clean_hooks
        )

        {
          'contract_version' => CONTRACT_VERSION,
          'slug' => clean_slug,
          'version' => clean_version,
          'capabilities' => clean_caps,
          'hooks' => clean_hooks,
          'manifest_sha256' => manifest_sha256
        }
      end

      def validate_slug!(slug)
        clean = slug.to_s.strip.downcase
        raise ArgumentError, "Invalid plugin slug: #{slug}" unless SLUG_RE.match?(clean)

        clean
      end

      def validate_version!(version)
        clean = version.to_s.strip
        raise ArgumentError, "Invalid plugin version: #{version}" unless VERSION_RE.match?(clean)

        clean
      end

      def validate_capabilities!(capabilities)
        list = Array(capabilities).map { |c| c.to_s.strip.downcase }.reject(&:empty?).uniq.sort
        raise ArgumentError, 'capabilities must not be empty' if list.empty?

        unapproved = list - ALLOWED_CAPABILITIES
        unless unapproved.empty?
          raise ArgumentError, "Unapproved capabilities rejected: #{unapproved.join(', ')}"
        end

        list
      end

      def validate_hooks!(hooks)
        list = Array(hooks).map { |h| h.to_s.strip }.reject(&:empty?).uniq.sort
        list.each do |hook|
          raise ArgumentError, "Invalid hook name: #{hook}" unless HOOK_NAME_RE.match?(hook)
        end
        list
      end

      def compute_manifest_sha256(slug:, version:, capabilities:, hooks:)
        canonical = {
          contract_version: CONTRACT_VERSION,
          slug: slug,
          version: version,
          capabilities: capabilities,
          hooks: hooks
        }
        Chartwebprem::RuntimePrimitives.sha256_hex(canonical)
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/plugin-runtime',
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
