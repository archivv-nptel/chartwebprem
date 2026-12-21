# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch9
    # R21-F42: Pre-Deployment AI Resolution Replay Simulator
    # Runs deterministic pre-deployment replays over historical ticket samples,
    # scrubs email PII before persistence, computes regression/net-gain metrics,
    # and falls back to small_model_dry_run when a tenant is in degraded mode.
    class F42ReplaySimulator
      FEATURE_ID = 'R21-F42'
      ENTITY_KEY = 'chartwebprem_ai_replay_runs_f42'
      EVENT_TYPE = 'com.meridian.r21.pre_deployment_ai_resolution_replay_simulator.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      EMAIL_REGEX = /[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}/i

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_replay(tenant_id:, actor_id:, samples:, label: nil, idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_replay_payload(tenant_id: tenant_id, samples: samples, label: label)
        end

        record = @repo.create_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          entity_key: ENTITY_KEY,
          payload: payload,
          actor_id: actor_id,
          idempotency_key: idempotency_key
        )
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_replay')
        build_envelope(record: record, latency_ms: latency_ms, action: 'replayed')
      end

      def get_replay(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Replay #{id} not found" unless record

        record
      end

      def list_replays(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_replay(tenant_id:, actor_id:, id:, expected_version:, samples: nil, label: nil)
        guard_tenant!(tenant_id)
        existing = get_replay(tenant_id: tenant_id, id: id)
        existing_payload = existing[:payload]
        next_samples = samples.nil? ? existing_payload['samples'] : samples
        next_label = label.nil? ? existing_payload['label'] : label
        updated_payload = build_replay_payload(tenant_id: tenant_id, samples: next_samples, label: next_label)

        updated, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          @repo.update_state(
            tenant_id: tenant_id,
            feature_id: FEATURE_ID,
            id: id,
            expected_version: expected_version,
            payload: updated_payload
          )
        end
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_replay')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_replay(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Replay #{id} not found" unless deleted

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

      def build_replay_payload(tenant_id:, samples:, label:)
        sample_list = Array(samples)
        raise ArgumentError, 'samples must not be empty' if sample_list.empty?

        sanitized_samples = sample_list.map { |sample| normalize_sample(sample) }
        baseline_resolved_count = sanitized_samples.count { |s| s['baseline_resolved'] }
        candidate_resolved_count = sanitized_samples.count { |s| s['candidate_resolved'] }
        regressions_count = sanitized_samples.count { |s| s['baseline_resolved'] && !s['candidate_resolved'] }
        degraded = @degraded_registry.degraded?(tenant_id)

        {
          'contract_version' => CONTRACT_VERSION,
          'label' => label&.to_s,
          'total_tickets' => sanitized_samples.length,
          'baseline_resolved_count' => baseline_resolved_count,
          'candidate_resolved_count' => candidate_resolved_count,
          'regressions_count' => regressions_count,
          'net_gain' => candidate_resolved_count - baseline_resolved_count,
          'safe_to_deploy' => regressions_count.zero?,
          'execution_mode' => degraded ? 'small_model_dry_run' : 'full_replay',
          'degraded_mode' => degraded,
          'samples' => sanitized_samples
        }
      end

      def normalize_sample(sample)
        raise ArgumentError, 'Each sample must be a Hash' unless sample.is_a?(Hash)

        ticket_id = fetch_value(sample, :ticket_id).to_s
        transcript = fetch_value(sample, :transcript).to_s.gsub(EMAIL_REGEX, '[REDACTED_EMAIL]')
        baseline_resolved = fetch_value(sample, :baseline_resolved) == true
        candidate_resolved = fetch_value(sample, :candidate_resolved) == true

        {
          'ticket_id' => ticket_id,
          'transcript' => transcript,
          'baseline_resolved' => baseline_resolved,
          'candidate_resolved' => candidate_resolved
        }
      end

      def fetch_value(hash, key)
        hash.key?(key) ? hash[key] : hash[key.to_s]
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/replay-simulator',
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
