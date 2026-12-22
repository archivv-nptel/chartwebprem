# frozen_string_literal: true

require 'json'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch2
    # R21-F06: R27 Live Voice & Screen-Share Escalation
    # Cost-based query planner with predicate pushdown, Reciprocal Rank Fusion (RRF),
    # R22 pre-filter bitmap intersection, checksummed state transitions, SSE progress,
    # and deterministic degraded-mode fallback.
    class F06VoiceEscalation
      FEATURE_ID = 'R21-F06'
      ENTITY_KEY = 'chartwebprem_core_f06_state_f06'
      EVENT_TYPE = 'com.meridian.r21.r27_live_voice_screen_share_escalation.v1'
      ALLOWED_MODES = %w[voice screen_share voice_and_screen].freeze
      RRF_K = 60.0

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_session(tenant_id:, actor_id:, mode:, conversation_id:, candidates: [], allowed_bitmap: nil, idempotency_key: nil)
        guard_tenant!(tenant_id)
        plan, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_escalation_plan(
            tenant_id: tenant_id,
            mode: mode,
            conversation_id: conversation_id,
            candidates: candidates,
            allowed_bitmap: allowed_bitmap
          )
        end

        record = @repo.create_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          entity_key: ENTITY_KEY,
          payload: plan,
          actor_id: actor_id,
          idempotency_key: idempotency_key
        )
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'escalate')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_session(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Escalation session #{id} not found" unless record

        record
      end

      def list_sessions(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_session(tenant_id:, actor_id:, id:, expected_version:, mode:, status: 'active', candidates: [], allowed_bitmap: nil)
        guard_tenant!(tenant_id)
        existing = get_session(tenant_id: tenant_id, id: id)
        plan, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_escalation_plan(
            tenant_id: tenant_id,
            mode: mode,
            conversation_id: existing[:payload]['conversation_id'],
            candidates: candidates,
            allowed_bitmap: allowed_bitmap
          )
        end

        updated = @repo.update_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          id: id,
          expected_version: expected_version,
          payload: plan,
          status: status
        )
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_session(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Escalation session #{id} not found" unless deleted

        { deleted: true, id: id.to_s, feature_id: FEATURE_ID }
      end

      def progress_stream(tenant_id:, id:)
        record = get_session(tenant_id: tenant_id, id: id)
        stages = %w[predicate_pushdown bitmap_intersection rrf_fusion media_ready]
        stages.each_with_index.map do |stage, idx|
          Chartwebprem::RuntimePrimitives.format_sse(
            event: 'voice_escalation.progress',
            id: "#{record[:id]}-#{idx}",
            data: { session_id: record[:id], stage: stage, step: idx + 1, total: stages.length }
          )
        end.join
      end

      def total_usage(tenant_id:)
        @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
      end

      private

      def guard_tenant!(tenant_id)
        raise Chartwebprem::RuntimePrimitives::RateLimitError, 'Rate limit exceeded' unless @rate_limiter.allow?(tenant_id)
        raise Chartwebprem::RuntimePrimitives::CircuitOpenError, 'Circuit breaker open' if @circuit_breaker.open?(tenant_id)
      end

      def build_escalation_plan(tenant_id:, mode:, conversation_id:, candidates:, allowed_bitmap:)
        clean_mode = mode.to_s.strip
        raise ArgumentError, "Unsupported escalation mode: #{clean_mode}" unless ALLOWED_MODES.include?(clean_mode)
        raise ArgumentError, 'conversation_id is required' if conversation_id.to_s.strip.empty?

        degraded = @degraded_registry.degraded?(tenant_id)
        ranked = degraded ? fallback_candidates(candidates, allowed_bitmap) : fuse_candidates(candidates, allowed_bitmap)
        body = {
          'mode' => clean_mode,
          'conversation_id' => conversation_id.to_s,
          'degraded_mode' => degraded,
          'planner' => degraded ? 'deterministic_fallback' : 'cost_based_rrf_bitmap',
          'ranked_agents' => ranked
        }
        body['audit_checksum'] = Chartwebprem::RuntimePrimitives.sha256_hex(JSON.generate(body))
        body
      end

      def fuse_candidates(candidates, allowed_bitmap)
        filtered = apply_predicate_and_bitmap(candidates, allowed_bitmap)
        by_latency = filtered.sort_by { |c| c['latency_ms'].to_f }
        by_quality = filtered.sort_by { |c| -c['quality_score'].to_f }

        scores = Hash.new(0.0)
        by_latency.each_with_index { |c, idx| scores[c['agent_id']] += 1.0 / (RRF_K + idx + 1) }
        by_quality.each_with_index { |c, idx| scores[c['agent_id']] += 1.0 / (RRF_K + idx + 1) }

        filtered.map do |c|
          c.merge('rrf_score' => scores[c['agent_id']].round(6))
        end.sort_by { |c| [-c['rrf_score'], c['agent_id']] }
      end

      def fallback_candidates(candidates, allowed_bitmap)
        apply_predicate_and_bitmap(candidates, allowed_bitmap)
          .sort_by { |c| [c['latency_ms'].to_f, c['agent_id']] }
          .map { |c| c.merge('rrf_score' => 0.0, 'fallback' => true) }
      end

      def apply_predicate_and_bitmap(candidates, allowed_bitmap)
        list = Array(candidates).map { |c| c.transform_keys(&:to_s) }
        # Predicate pushdown: drop offline or overloaded agents before ranking
        pushed = list.select { |c| c.fetch('online', true) && c.fetch('active_calls', 0).to_i < 5 }
        return pushed if allowed_bitmap.nil?

        allowed_set = Array(allowed_bitmap).map(&:to_s)
        pushed.select { |c| allowed_set.include?(c['agent_id'].to_s) }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/voice-escalation',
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
