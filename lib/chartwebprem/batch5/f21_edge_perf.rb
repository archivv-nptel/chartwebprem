# frozen_string_literal: true

require 'json'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch5
    # R21-F21: Edge Caching, Streaming & Latency Optimization
    # Singleflight request coalescing key hashing (SHA-256), P50/P95/P99 latency computation,
    # >= 40% P95 reduction SLA evaluation, and adaptive edge TTL calculation.
    class F21EdgePerf
      FEATURE_ID = 'R21-F21'
      ENTITY_KEY = 'chartwebprem_perf_benchmark_runs_f21'
      EVENT_TYPE = 'com.meridian.r21.edge_caching_streaming_latency_optimization.v1'
      MIN_REDUCTION_SLA_PCT = 40.0

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_benchmark(tenant_id:, actor_id:, route_key:, baseline_samples_ms:, optimized_samples_ms:, cache_hit_rate: 0.85, idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_benchmark_payload(
            tenant_id: tenant_id,
            route_key: route_key,
            baseline_samples_ms: baseline_samples_ms,
            optimized_samples_ms: optimized_samples_ms,
            cache_hit_rate: cache_hit_rate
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_benchmark')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_benchmark(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Benchmark #{id} not found" unless record

        record
      end

      def list_benchmarks(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_benchmark(tenant_id:, actor_id:, id:, expected_version:, baseline_samples_ms:, optimized_samples_ms:, cache_hit_rate: 0.85)
        guard_tenant!(tenant_id)
        existing = get_benchmark(tenant_id: tenant_id, id: id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_benchmark_payload(
            tenant_id: tenant_id,
            route_key: existing[:payload]['route_key'],
            baseline_samples_ms: baseline_samples_ms,
            optimized_samples_ms: optimized_samples_ms,
            cache_hit_rate: cache_hit_rate
          )
        end

        updated = @repo.update_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          id: id,
          expected_version: expected_version,
          payload: payload
        )
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_benchmark')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_benchmark(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Benchmark #{id} not found" unless deleted

        { deleted: true, id: id.to_s, feature_id: FEATURE_ID }
      end

      def singleflight_key(tenant_id:, route_key:, query_params: {})
        canonical = JSON.generate(query_params.transform_keys(&:to_s).sort.to_h)
        Chartwebprem::RuntimePrimitives.sha256_hex("#{tenant_id}:#{route_key}:#{canonical}")
      end

      def total_usage(tenant_id:)
        @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
      end

      private

      def guard_tenant!(tenant_id)
        raise Chartwebprem::RuntimePrimitives::RateLimitError, 'Rate limit exceeded' unless @rate_limiter.allow?(tenant_id)
        raise Chartwebprem::RuntimePrimitives::CircuitOpenError, 'Circuit breaker open' if @circuit_breaker.open?(tenant_id)
      end

      def build_benchmark_payload(tenant_id:, route_key:, baseline_samples_ms:, optimized_samples_ms:, cache_hit_rate:)
        clean_route = route_key.to_s.strip
        raise ArgumentError, 'route_key is required' if clean_route.empty?

        base = validate_samples!(baseline_samples_ms, 'baseline_samples_ms')
        opt = validate_samples!(optimized_samples_ms, 'optimized_samples_ms')
        hit_rate = cache_hit_rate.to_f
        raise ArgumentError, 'cache_hit_rate must be between 0.0 and 1.0' unless hit_rate.between?(0.0, 1.0)

        degraded = @degraded_registry.degraded?(tenant_id)
        base_p95 = percentile(base, 0.95)
        opt_p95 = degraded ? base_p95 : percentile(opt, 0.95)
        reduction = (((base_p95 - opt_p95) / base_p95) * 100.0).round(2)

        {
          'route_key' => clean_route,
          'singleflight_key_sha256' => singleflight_key(tenant_id: tenant_id, route_key: clean_route),
          'baseline_p50_ms' => percentile(base, 0.50),
          'baseline_p95_ms' => base_p95,
          'optimized_p50_ms' => degraded ? percentile(base, 0.50) : percentile(opt, 0.50),
          'optimized_p95_ms' => opt_p95,
          'reduction_pct' => reduction,
          'sla_met' => reduction >= MIN_REDUCTION_SLA_PCT,
          'cache_hit_rate' => hit_rate.round(4),
          'recommended_ttl_seconds' => degraded ? 0 : (30 + (hit_rate * 270)).round,
          'degraded_mode' => degraded
        }
      end

      def validate_samples!(samples, field_name)
        vals = Array(samples).map(&:to_f)
        raise ArgumentError, "#{field_name} must be non-empty" if vals.empty?
        raise ArgumentError, "#{field_name} must contain positive numbers" if vals.any? { |v| v <= 0.0 }

        vals.sort
      end

      def percentile(sorted_vals, quantile)
        idx = ((sorted_vals.length - 1) * quantile).ceil
        sorted_vals[[idx, sorted_vals.length - 1].min].round(2)
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/edge-perf',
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
