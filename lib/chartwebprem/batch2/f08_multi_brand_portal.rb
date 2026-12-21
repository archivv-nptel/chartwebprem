# frozen_string_literal: true

require 'json'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch2
    # R21-F08: Multi-Brand Help Center Portal
    # Capability-based V8/WASM/microVM isolate scheduler for multi-brand portals with
    # fail-closed capability manifest validation, deterministic lifecycle hooks
    # (init -> mount -> render -> teardown), versioned ABI lenses (v1/v2), SHA-256 bundle
    # checksums, degraded-mode static fallback, optimistic locking, and CloudEvents 1.0.
    class F08MultiBrandPortal
      FEATURE_ID = 'R21-F08'
      ENTITY_KEY = 'chartwebprem_core_f08_state_f08'
      EVENT_TYPE = 'com.meridian.r21.multi_brand_help_center_portal.v1'
      ALLOWED_CAPABILITIES = %w[read_articles render_theme custom_domain search_index analytics_beacon].freeze
      SUPPORTED_ABI_VERSIONS = %w[v1 v2].freeze
      ALLOWED_RUNTIMES = %w[v8 wasm microvm].freeze
      LIFECYCLE_HOOKS = %w[init mount render teardown].freeze
      NEXT_HOOK_MAP = {
        nil => %w[init],
        'init' => %w[mount teardown],
        'mount' => %w[render teardown],
        'render' => %w[render teardown],
        'teardown' => %w[init]
      }.freeze

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_portal(tenant_id:, actor_id:, brand_name:, domain:, capabilities:, theme: {}, abi_version: 'v1',
                        runtime: 'wasm', idempotency_key: nil)
        guard_tenant!(tenant_id)
        degraded = @degraded_registry.degraded?(tenant_id)
        bundle, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_portal_bundle(
            brand_name: brand_name,
            domain: domain,
            capabilities: capabilities,
            theme: theme,
            abi_version: abi_version,
            runtime: runtime,
            degraded_mode: degraded
          )
        end

        record = @repo.create_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          entity_key: ENTITY_KEY,
          payload: bundle,
          actor_id: actor_id,
          idempotency_key: idempotency_key
        )
        @repo.record_usage(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          actor_id: actor_id,
          units: 1,
          operation: 'create_portal'
        )
        build_envelope(record: record, latency_ms: latency_ms, action: 'created', degraded_mode: degraded)
      end

      def get_portal(tenant_id:, id:, abi_version: nil)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Portal #{id} not found" unless record

        return project_abi_lens(record, abi_version: abi_version) if abi_version

        record
      end

      def list_portals(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_portal(tenant_id:, actor_id:, id:, expected_version:, brand_name:, domain:, capabilities:, theme: {},
                        abi_version: 'v1', runtime: 'wasm')
        guard_tenant!(tenant_id)
        existing = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Portal #{id} not found" unless existing

        degraded = @degraded_registry.degraded?(tenant_id)
        bundle, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_portal_bundle(
            brand_name: brand_name,
            domain: domain,
            capabilities: capabilities,
            theme: theme,
            abi_version: abi_version,
            runtime: runtime,
            degraded_mode: degraded,
            existing_payload: existing[:payload]
          )
        end

        updated = @repo.update_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          id: id,
          expected_version: expected_version,
          payload: bundle
        )
        @repo.record_usage(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          actor_id: actor_id,
          units: 1,
          operation: 'update_portal'
        )
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated', degraded_mode: degraded)
      end

      def delete_portal(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Portal #{id} not found" unless deleted

        { deleted: true, id: id.to_s, feature_id: FEATURE_ID }
      end

      def execute_isolate_hook(tenant_id:, actor_id:, id:, hook:, context: {})
        guard_tenant!(tenant_id)
        clean_hook = validate_hook!(hook)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Portal #{id} not found" unless record

        degraded = @degraded_registry.degraded?(tenant_id)
        payload = record[:payload] || {}
        current_hook = payload['current_hook']
        allowed_next = NEXT_HOOK_MAP.fetch(current_hook, [])
        unless allowed_next.include?(clean_hook)
          raise ArgumentError, "Invalid lifecycle transition from #{current_hook || 'none'} to #{clean_hook}"
        end

        transition, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_transition(
            record: record,
            hook: clean_hook,
            actor_id: actor_id,
            context: context,
            degraded: degraded
          )
        end

        history = Array(payload['lifecycle_history']) + [transition]
        updated_payload = payload.merge(
          'current_hook' => clean_hook,
          'isolate_status' => degraded ? 'static_fallback' : isolate_status_for(clean_hook),
          'degraded_mode' => degraded,
          'static_fallback' => degraded,
          'lifecycle_history' => history
        )
        updated_payload['bundle_sha256'] = compute_bundle_checksum(updated_payload)

        updated = @repo.update_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          id: id,
          expected_version: record[:version],
          payload: updated_payload
        )
        @repo.record_usage(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          actor_id: actor_id,
          units: 1,
          operation: "hook:#{clean_hook}"
        )
        build_envelope(
          record: updated,
          latency_ms: latency_ms,
          action: "hook_#{clean_hook}",
          degraded_mode: degraded
        ).merge(
          hook: clean_hook,
          transition: transition,
          static_fallback: degraded ? static_fallback_shell(updated_payload) : nil
        )
      end

      def project_abi_lens(record, abi_version:)
        target = abi_version.to_s.strip.downcase
        unless SUPPORTED_ABI_VERSIONS.include?(target)
          raise ArgumentError, "Unsupported ABI version: #{abi_version.inspect}"
        end

        payload = record[:payload] || {}
        projected_payload = target == 'v1' ? project_v1(payload) : project_v2(payload)
        record.merge(abi_version: target, payload: projected_payload)
      end

      def portal_stream(tenant_id:, id:)
        record = get_portal(tenant_id: tenant_id, id: id)
        payload = record[:payload] || {}
        completed = Array(payload['lifecycle_history']).map { |entry| entry['hook'] }
        degraded = @degraded_registry.degraded?(tenant_id) || payload['degraded_mode'] == true

        frames = LIFECYCLE_HOOKS.each_with_index.map do |hook, idx|
          status = if degraded && hook == 'render'
                     'static_fallback'
                   elsif completed.include?(hook)
                     'completed'
                   else
                     'pending'
                   end
          Chartwebprem::RuntimePrimitives.format_sse(
            event: 'portal.lifecycle',
            id: "#{record[:id]}-#{idx}",
            data: {
              portal_id: record[:id],
              step: idx + 1,
              total: LIFECYCLE_HOOKS.length,
              hook: hook,
              status: status,
              degraded_mode: degraded
            }
          )
        end
        frames.join
      end

      def total_usage(tenant_id:)
        @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
      end

      private

      def guard_tenant!(tenant_id)
        raise Chartwebprem::RuntimePrimitives::RateLimitError, 'Rate limit exceeded' unless @rate_limiter.allow?(tenant_id)
        raise Chartwebprem::RuntimePrimitives::CircuitOpenError, 'Circuit breaker open' if @circuit_breaker.open?(tenant_id)
      end

      def validate_capabilities!(capabilities)
        raise ArgumentError, 'capabilities must be a non-empty Array' unless capabilities.is_a?(Array) && !capabilities.empty?

        normalized = capabilities.map { |cap| cap.to_s.strip }.reject(&:empty?).uniq
        raise ArgumentError, 'capabilities must contain at least one valid entry' if normalized.empty?

        forbidden = normalized - ALLOWED_CAPABILITIES
        unless forbidden.empty?
          raise ArgumentError, "Unauthorized capabilities requested: #{forbidden.join(', ')}"
        end

        normalized.sort
      end

      def validate_abi_version!(abi_version)
        clean = abi_version.to_s.strip.downcase
        return clean if SUPPORTED_ABI_VERSIONS.include?(clean)

        raise ArgumentError, "Unsupported ABI version: #{abi_version.inspect}"
      end

      def validate_runtime!(runtime)
        clean = runtime.to_s.strip.downcase
        return clean if ALLOWED_RUNTIMES.include?(clean)

        raise ArgumentError, "Unsupported isolate runtime: #{runtime.inspect}"
      end

      def validate_hook!(hook)
        clean = hook.to_s.strip.downcase
        return clean if LIFECYCLE_HOOKS.include?(clean)

        raise ArgumentError, "Unsupported lifecycle hook: #{hook.inspect}"
      end

      def build_portal_bundle(brand_name:, domain:, capabilities:, theme:, abi_version:, runtime:, degraded_mode:,
                              existing_payload: nil)
        clean_brand = brand_name.to_s.strip
        clean_domain = domain.to_s.strip.downcase
        raise ArgumentError, 'brand_name is required' if clean_brand.empty?
        raise ArgumentError, 'domain is required' if clean_domain.empty?
        raise ArgumentError, 'theme must be a Hash' unless theme.is_a?(Hash)

        manifest = validate_capabilities!(capabilities)
        clean_abi = validate_abi_version!(abi_version)
        clean_runtime = validate_runtime!(runtime)
        clean_theme = theme.transform_keys(&:to_s)

        bundle = {
          'brand_name' => clean_brand,
          'domain' => clean_domain,
          'capabilities' => manifest,
          'theme' => clean_theme,
          'abi_version' => clean_abi,
          'runtime' => clean_runtime,
          'current_hook' => existing_payload ? existing_payload['current_hook'] : nil,
          'isolate_status' => degraded_mode ? 'static_fallback' : (existing_payload&.fetch('isolate_status', 'scheduled') || 'scheduled'),
          'degraded_mode' => degraded_mode,
          'static_fallback' => degraded_mode,
          'lifecycle_history' => existing_payload ? Array(existing_payload['lifecycle_history']) : []
        }
        bundle['static_html_shell'] = static_fallback_shell(bundle) if degraded_mode
        bundle['bundle_sha256'] = compute_bundle_checksum(bundle)
        bundle
      end

      def build_transition(record:, hook:, actor_id:, context:, degraded:)
        raise ArgumentError, 'context must be a Hash' unless context.is_a?(Hash)

        payload = record[:payload] || {}
        {
          'hook' => hook,
          'actor_id' => actor_id.to_s,
          'runtime' => payload['runtime'].to_s,
          'capabilities' => Array(payload['capabilities']),
          'degraded_mode' => degraded,
          'mode' => degraded ? 'static_fallback' : 'isolate',
          'context_keys' => context.keys.map(&:to_s).sort,
          'executed_at' => Time.now.utc.iso8601
        }
      end

      def isolate_status_for(hook)
        case hook
        when 'init' then 'initialized'
        when 'mount' then 'mounted'
        when 'render' then 'rendered'
        when 'teardown' then 'terminated'
        else 'scheduled'
        end
      end

      def static_fallback_shell(payload)
        brand = payload['brand_name'].to_s
        domain = payload['domain'].to_s
        "<!doctype html><html><head><title>#{brand} Help Center</title></head>" \
          "<body data-domain=\"#{domain}\" data-mode=\"static-fallback\"><h1>#{brand}</h1></body></html>"
      end

      def compute_bundle_checksum(payload)
        canonical = {
          brand_name: payload['brand_name'],
          domain: payload['domain'],
          capabilities: Array(payload['capabilities']).sort,
          theme: payload['theme'],
          abi_version: payload['abi_version'],
          runtime: payload['runtime'],
          current_hook: payload['current_hook'],
          degraded_mode: payload['degraded_mode']
        }
        Chartwebprem::RuntimePrimitives.sha256_hex(JSON.generate(canonical))
      end

      def project_v1(payload)
        {
          'abi_version' => 'v1',
          'brand_name' => payload['brand_name'] || payload.dig('identity', 'brand_name'),
          'domain' => payload['domain'] || payload.dig('identity', 'domain'),
          'capabilities' => Array(payload['capabilities'] || payload.dig('sandbox', 'capabilities')).sort,
          'theme' => payload['theme'] || payload.dig('presentation', 'theme') || {},
          'runtime' => payload['runtime'] || payload.dig('sandbox', 'runtime') || 'wasm',
          'degraded_mode' => payload['degraded_mode'] == true || payload.dig('presentation', 'static_fallback') == true,
          'bundle_sha256' => payload['bundle_sha256'] || payload.dig('integrity', 'bundle_sha256')
        }
      end

      def project_v2(payload)
        degraded = payload['degraded_mode'] == true || payload.dig('presentation', 'static_fallback') == true
        {
          'abi_version' => 'v2',
          'identity' => {
            'brand_name' => payload['brand_name'] || payload.dig('identity', 'brand_name'),
            'domain' => payload['domain'] || payload.dig('identity', 'domain')
          },
          'sandbox' => {
            'runtime' => payload['runtime'] || payload.dig('sandbox', 'runtime') || 'wasm',
            'capabilities' => Array(payload['capabilities'] || payload.dig('sandbox', 'capabilities')).sort,
            'isolate_status' => payload['isolate_status'] || payload.dig('sandbox', 'isolate_status') || 'scheduled'
          },
          'presentation' => {
            'theme' => payload['theme'] || payload.dig('presentation', 'theme') || {},
            'static_fallback' => degraded
          },
          'integrity' => {
            'bundle_sha256' => payload['bundle_sha256'] || payload.dig('integrity', 'bundle_sha256')
          },
          'lifecycle' => {
            'current_hook' => payload['current_hook'] || payload.dig('lifecycle', 'current_hook'),
            'history' => Array(payload['lifecycle_history'] || payload.dig('lifecycle', 'history'))
          }
        }
      end

      def build_envelope(record:, latency_ms:, action:, degraded_mode:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/multi_brand_portals',
          subject: record[:id],
          tenant_id: record[:tenant_id],
          data: {
            action: action,
            version: record[:version],
            entity_key: ENTITY_KEY,
            degraded_mode: degraded_mode,
            bundle_sha256: record[:payload]['bundle_sha256']
          }
        )
        {
          feature_id: FEATURE_ID,
          entity_key: ENTITY_KEY,
          degraded_mode: degraded_mode,
          record: record,
          event: event,
          latency_ms: latency_ms
        }
      end
    end
  end
end
