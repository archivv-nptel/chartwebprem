# frozen_string_literal: true

require 'digest'
require 'json'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch5
    # R21-F25: R16 Feature Flags & Controlled Rollout SDK.
    # Provides deterministic SHA-256 sticky bucketing, weighted variant allocation,
    # allowlist overrides, kill-switch and per-tenant degraded-mode fallbacks,
    # optimistic locking, Idempotency-Key replay, immutable usage ledgering, and CloudEvents 1.0.
    class F25FeatureFlags
      FEATURE_ID = 'R21-F25'
      ENTITY_KEY = 'chartwebprem_experiment_assignments_f25'
      EVENT_TYPE = 'com.meridian.r21.r16_feature_flags_controlled_rollout_sdk.v1'
      CONTRACT_VERSION = 'contracts.telemetry.otel.v1'
      BUCKET_SCALE = 10_000

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_flag(tenant_id:, actor_id:, flag_key:, rollout_pct:, variants: nil, allowlist: [],
                      kill_switch: false, default_variant: 'control', idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_flag_payload(
            tenant_id: tenant_id,
            flag_key: flag_key,
            rollout_pct: rollout_pct,
            variants: variants,
            allowlist: allowlist,
            kill_switch: kill_switch,
            default_variant: default_variant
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_flag')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_flag(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Feature flag #{id} not found" unless record

        record
      end

      def list_flags(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_flag(tenant_id:, actor_id:, id:, expected_version:, rollout_pct: nil, variants: nil,
                      allowlist: nil, kill_switch: nil, default_variant: nil, status: 'active')
        guard_tenant!(tenant_id)
        existing = get_flag(tenant_id: tenant_id, id: id)
        old = existing[:payload]
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          new_rollout = rollout_pct.nil? ? old['rollout_pct'] : validate_rollout_pct!(rollout_pct)
          new_variants = variants.nil? ? old['variants'] : normalize_variants!(variants)
          new_allowlist = allowlist.nil? ? old['allowlist'] : normalize_allowlist(allowlist)
          new_kill_switch = kill_switch.nil? ? old['kill_switch'] : (kill_switch ? true : false)
          new_default = default_variant.nil? ? old['default_variant'] : validate_default_variant!(default_variant)
          old.merge(
            'rollout_pct' => new_rollout,
            'variants' => new_variants,
            'allowlist' => new_allowlist,
            'kill_switch' => new_kill_switch,
            'default_variant' => new_default,
            'degraded_mode' => @degraded_registry.degraded?(tenant_id),
            'contract_version' => CONTRACT_VERSION
          )
        end

        updated = @repo.update_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          id: id,
          expected_version: expected_version,
          payload: payload,
          status: status
        )
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_flag')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_flag(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Feature flag #{id} not found" unless deleted

        { deleted: true, id: id.to_s, feature_id: FEATURE_ID }
      end

      def evaluate_flag(tenant_id:, id:, subject_id:)
        guard_tenant!(tenant_id)
        clean_subject = subject_id.to_s.strip
        raise ArgumentError, 'subject_id is required' if clean_subject.empty?

        record = get_flag(tenant_id: tenant_id, id: id)
        payload = record[:payload]
        degraded = @degraded_registry.degraded?(tenant_id)

        decision, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          compute_evaluation(tenant_id: tenant_id, payload: payload, subject_id: clean_subject, degraded: degraded)
        end

        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/feature-flags',
          subject: record[:id],
          tenant_id: tenant_id,
          data: {
            action: 'evaluated',
            flag_key: payload['flag_key'],
            subject_id: clean_subject,
            variant: decision[:variant],
            reason: decision[:reason],
            bucket_bps: decision[:bucket_bps],
            contract_version: CONTRACT_VERSION
          }
        )

        decision.merge(
          feature_id: FEATURE_ID,
          entity_key: ENTITY_KEY,
          contract_version: CONTRACT_VERSION,
          flag_id: record[:id],
          flag_key: payload['flag_key'],
          subject_id: clean_subject,
          rollout_pct: payload['rollout_pct'],
          degraded_mode: degraded,
          event: event,
          latency_ms: latency_ms
        )
      end

      def total_usage(tenant_id:)
        @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
      end

      def self.bucket_bps_for(tenant_id:, flag_key:, subject_id:)
        Digest::SHA256.hexdigest("#{tenant_id}:#{flag_key}:#{subject_id}")[0, 8].to_i(16) % BUCKET_SCALE
      end

      private

      def guard_tenant!(tenant_id)
        raise Chartwebprem::RuntimePrimitives::RateLimitError, 'Rate limit exceeded' unless @rate_limiter.allow?(tenant_id)
        raise Chartwebprem::RuntimePrimitives::CircuitOpenError, 'Circuit breaker open' if @circuit_breaker.open?(tenant_id)
      end

      def build_flag_payload(tenant_id:, flag_key:, rollout_pct:, variants:, allowlist:, kill_switch:, default_variant:)
        clean_key = flag_key.to_s.strip
        raise ArgumentError, 'flag_key is required' if clean_key.empty?

        {
          'flag_key' => clean_key,
          'rollout_pct' => validate_rollout_pct!(rollout_pct),
          'variants' => normalize_variants!(variants),
          'allowlist' => normalize_allowlist(allowlist),
          'kill_switch' => kill_switch ? true : false,
          'default_variant' => validate_default_variant!(default_variant),
          'degraded_mode' => @degraded_registry.degraded?(tenant_id),
          'contract_version' => CONTRACT_VERSION
        }
      end

      def validate_rollout_pct!(rollout_pct)
        unless rollout_pct.is_a?(Numeric) && rollout_pct >= 0 && rollout_pct <= 100
          raise ArgumentError, 'rollout_pct must be a number between 0 and 100'
        end

        rollout_pct.to_f
      end

      def validate_default_variant!(default_variant)
        clean = default_variant.to_s.strip
        raise ArgumentError, 'default_variant is required' if clean.empty?

        clean
      end

      def normalize_allowlist(allowlist)
        Array(allowlist).map { |item| item.to_s.strip }.reject(&:empty?).uniq
      end

      def normalize_variants!(variants)
        return nil if variants.nil?

        entries = if variants.is_a?(Hash)
                    variants.map { |name, weight| { 'name' => name.to_s.strip, 'weight' => weight } }
                  elsif variants.is_a?(Array)
                    variants.map do |entry|
                      name = (entry[:name] || entry['name']).to_s.strip
                      weight = entry.key?(:weight) ? entry[:weight] : entry['weight']
                      { 'name' => name, 'weight' => weight }
                    end
                  else
                    raise ArgumentError, 'variants must be a Hash or Array of { name, weight } entries'
                  end

        raise ArgumentError, 'variants cannot be empty when provided' if entries.empty?

        total_weight = 0.0
        normalized = entries.map do |entry|
          raise ArgumentError, 'variant name is required' if entry['name'].empty?
          raise ArgumentError, 'variant weight must be a non-negative number' unless entry['weight'].is_a?(Numeric) && entry['weight'] >= 0

          total_weight += entry['weight'].to_f
          { 'name' => entry['name'], 'weight' => entry['weight'].to_f }
        end

        raise ArgumentError, "variant weights must sum to 100 (got #{total_weight})" unless (total_weight - 100.0).abs < 1e-6

        normalized
      end

      def compute_evaluation(tenant_id:, payload:, subject_id:, degraded:)
        flag_key = payload['flag_key']
        default_variant = payload['default_variant'] || 'control'
        bucket_bps = self.class.bucket_bps_for(tenant_id: tenant_id, flag_key: flag_key, subject_id: subject_id)

        if payload['kill_switch']
          return { variant: default_variant, enabled: false, reason: 'kill_switch', bucket_bps: bucket_bps }
        end

        if degraded
          return { variant: default_variant, enabled: false, reason: 'degraded_mode', bucket_bps: bucket_bps }
        end

        if Array(payload['allowlist']).include?(subject_id)
          variant = allowlist_variant(payload['variants'], default_variant)
          return { variant: variant, enabled: true, reason: 'allowlist', bucket_bps: bucket_bps }
        end

        rollout_bps = (payload['rollout_pct'].to_f * 100.0).round
        if bucket_bps < rollout_bps
          variant = select_variant(payload['variants'], bucket_bps, rollout_bps)
          { variant: variant, enabled: true, reason: 'rollout', bucket_bps: bucket_bps }
        else
          { variant: default_variant, enabled: false, reason: 'holdback', bucket_bps: bucket_bps }
        end
      end

      def allowlist_variant(variants, default_variant)
        return 'treatment' if variants.nil? || variants.empty?

        non_default = variants.find { |v| v['name'] != default_variant }
        non_default ? non_default['name'] : variants.first['name']
      end

      def select_variant(variants, bucket_bps, rollout_bps)
        return 'treatment' if variants.nil? || variants.empty?

        scaled_bps = rollout_bps.positive? ? ((bucket_bps * BUCKET_SCALE) / rollout_bps) : 0
        cursor = 0
        variants.each do |entry|
          cursor += (entry['weight'].to_f * 100.0).round
          return entry['name'] if scaled_bps < cursor
        end
        variants.last['name']
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/feature-flags',
          subject: record[:id],
          tenant_id: record[:tenant_id],
          data: {
            action: action,
            version: record[:version],
            entity_key: ENTITY_KEY,
            contract_version: CONTRACT_VERSION
          }
        )
        {
          feature_id: FEATURE_ID,
          entity_key: ENTITY_KEY,
          contract_version: CONTRACT_VERSION,
          record: record,
          event: event,
          latency_ms: latency_ms
        }
      end
    end
  end
end
