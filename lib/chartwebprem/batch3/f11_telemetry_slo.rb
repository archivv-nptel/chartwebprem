# frozen_string_literal: true

require 'json'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch3
    # R21-F11: R07 Telemetry, Error & Usage Metering Hook
    # Head + tail-based adaptive sampling preserving 100% of errors, high-latency traces,
    # and cost anomalies, plus SLO burn-rate computation and deterministic degraded fallback.
    class F11TelemetrySlo
      FEATURE_ID = 'R21-F11'
      ENTITY_KEY = 'chartwebprem_telemetry_slo_windows_f11'
      EVENT_TYPE = 'com.meridian.r21.r07_telemetry_error_usage_metering_hook.v1'
      CONTRACT_VERSION = 'contracts.telemetry.otel.v1'

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_window(tenant_id:, actor_id:, service_name:, head_sample_rate: 0.1,
                        latency_threshold_ms: 500.0, cost_threshold_usd: 0.05,
                        target_availability: 0.999, traces: [], idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_window_payload(
            tenant_id: tenant_id,
            service_name: service_name,
            head_sample_rate: head_sample_rate,
            latency_threshold_ms: latency_threshold_ms,
            cost_threshold_usd: cost_threshold_usd,
            target_availability: target_availability,
            traces: traces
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'ingest_window')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_window(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "SLO window #{id} not found" unless record

        record
      end

      def list_windows(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_window(tenant_id:, actor_id:, id:, expected_version:, head_sample_rate:, traces: [])
        guard_tenant!(tenant_id)
        existing = get_window(tenant_id: tenant_id, id: id)
        old = existing[:payload]
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_window_payload(
            tenant_id: tenant_id,
            service_name: old['service_name'],
            head_sample_rate: head_sample_rate,
            latency_threshold_ms: old['latency_threshold_ms'],
            cost_threshold_usd: old['cost_threshold_usd'],
            target_availability: old['target_availability'],
            traces: traces
          )
        end

        updated = @repo.update_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          id: id,
          expected_version: expected_version,
          payload: payload
        )
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_window')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_window(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "SLO window #{id} not found" unless deleted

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

      def build_window_payload(tenant_id:, service_name:, head_sample_rate:, latency_threshold_ms:,
                               cost_threshold_usd:, target_availability:, traces:)
        clean_service = service_name.to_s.strip
        raise ArgumentError, 'service_name is required' if clean_service.empty?

        rate = head_sample_rate.to_f
        raise ArgumentError, 'head_sample_rate must be within 0.0..1.0' unless rate.between?(0.0, 1.0)

        target = target_availability.to_f
        raise ArgumentError, 'target_availability must be within (0.5, 1.0)' unless target > 0.5 && target < 1.0

        degraded = @degraded_registry.degraded?(tenant_id)
        normalized = Array(traces).map { |t| t.transform_keys(&:to_s) }
        kept = sample_traces(normalized, rate, latency_threshold_ms.to_f, cost_threshold_usd.to_f, degraded)
        error_count = normalized.count { |t| t['status'].to_s == 'error' }
        error_rate = normalized.empty? ? 0.0 : (error_count.to_f / normalized.length)
        error_budget = 1.0 - target
        burn_rate = (error_rate / error_budget).round(4)

        body = {
          'contract_version' => CONTRACT_VERSION,
          'service_name' => clean_service,
          'head_sample_rate' => rate,
          'latency_threshold_ms' => latency_threshold_ms.to_f,
          'cost_threshold_usd' => cost_threshold_usd.to_f,
          'target_availability' => target,
          'degraded_mode' => degraded,
          'total_traces' => normalized.length,
          'kept_traces' => kept,
          'observed_error_rate' => error_rate.round(6),
          'burn_rate' => burn_rate,
          'slo_alert' => burn_rate >= 2.0
        }
        body['window_sha256'] = Chartwebprem::RuntimePrimitives.sha256_hex(JSON.generate(body))
        body
      end

      def sample_traces(traces, head_rate, lat_thresh, cost_thresh, degraded)
        traces.each_with_object([]) do |trace, kept|
          reason = tail_keep_reason(trace, lat_thresh, cost_thresh)
          if reason
            kept << trace.merge('sampling_reason' => reason)
          elsif !degraded && head_sampled?(trace['trace_id'].to_s, head_rate)
            kept << trace.merge('sampling_reason' => 'head_deterministic')
          end
        end
      end

      def tail_keep_reason(trace, lat_thresh, cost_thresh)
        return 'tail_error' if trace['status'].to_s == 'error'
        return 'tail_high_latency' if trace['latency_ms'].to_f > lat_thresh
        return 'tail_cost_anomaly' if trace['cost_usd'].to_f > cost_thresh

        nil
      end

      def head_sampled?(trace_id, rate)
        return false if rate <= 0.0
        return true if rate >= 1.0

        digest = Chartwebprem::RuntimePrimitives.sha256_hex(trace_id)
        bucket = digest[0, 8].to_i(16).to_f / 0xffffffff
        bucket < rate
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/telemetry-slo',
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
