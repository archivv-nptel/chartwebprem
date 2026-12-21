# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch11
    # R21-F53: Skills, Language & Capacity-Weighted Routing Engine
    # Routes tickets to available agents scored by language match, required skills,
    # capacity headroom, and queue age priority boost, with degraded least-loaded fallback.
    class F53SkillsRoutingEngine
      FEATURE_ID = 'R21-F53'
      ENTITY_KEY = 'chartwebprem_skill_routes_f53'
      EVENT_TYPE = 'com.meridian.r21.skills_language_capacity_weighted_routing_engine.v1'
      CONTRACT_VERSION = 'internal.core.v1'

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_route(tenant_id:, actor_id:, ticket_id:, required_language:, candidates:,
                       required_skills: [], queue_age_minutes: 0, idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_route_payload(
            tenant_id: tenant_id,
            ticket_id: ticket_id,
            required_language: required_language,
            required_skills: required_skills,
            queue_age_minutes: queue_age_minutes,
            candidates: candidates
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_route')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_route(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Skill route #{id} not found" unless record

        record
      end

      def list_routes(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_route(tenant_id:, actor_id:, id:, expected_version:, required_language: nil,
                       required_skills: nil, candidates: nil, queue_age_minutes: nil)
        guard_tenant!(tenant_id)
        existing = get_route(tenant_id: tenant_id, id: id)
        p = existing[:payload]
        updated_payload = build_route_payload(
          tenant_id: tenant_id,
          ticket_id: p['ticket_id'],
          required_language: required_language.nil? ? p['required_language'] : required_language,
          required_skills: required_skills.nil? ? p['required_skills'] : required_skills,
          queue_age_minutes: queue_age_minutes.nil? ? p['queue_age_minutes'] : queue_age_minutes,
          candidates: candidates.nil? ? p['candidates'] : candidates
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_route')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_route(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Skill route #{id} not found" unless deleted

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

      def build_route_payload(tenant_id:, ticket_id:, required_language:, required_skills:, queue_age_minutes:, candidates:)
        tid = ticket_id.to_s.strip
        raise ArgumentError, 'ticket_id is required' if tid.empty?

        lang = required_language.to_s.strip
        raise ArgumentError, 'required_language is required' if lang.empty?

        raise ArgumentError, 'required_skills must be an Array' unless required_skills.is_a?(Array)

        skills = required_skills.map { |s| s.to_s.strip }.reject(&:empty?).uniq

        age = Integer(queue_age_minutes)
        raise ArgumentError, 'queue_age_minutes must be >= 0' if age.negative?

        normalized_candidates = normalize_candidates!(candidates)
        degraded = @degraded_registry.degraded?(tenant_id)
        available = normalized_candidates.select { |c| c['active_load'] < c['max_capacity'] }
        age_priority_boost = (age / 10) * 5

        routing = resolve_routing(
          available: available,
          required_language: lang,
          required_skills: skills,
          age_priority_boost: age_priority_boost,
          degraded: degraded
        )

        {
          'contract_version' => CONTRACT_VERSION,
          'ticket_id' => tid,
          'required_language' => lang,
          'required_skills' => skills,
          'queue_age_minutes' => age,
          'age_priority_boost' => age_priority_boost,
          'candidates' => normalized_candidates,
          'assigned_agent_id' => routing[:assigned_agent_id],
          'routing_status' => routing[:routing_status],
          'winning_score' => routing[:winning_score],
          'scored_candidates' => routing[:scored_candidates],
          'degraded_mode' => degraded
        }
      end

      def normalize_candidates!(candidates)
        raise ArgumentError, 'candidates must be a non-empty Array' unless candidates.is_a?(Array) && !candidates.empty?

        candidates.map do |raw|
          raise ArgumentError, 'each candidate must be a Hash' unless raw.is_a?(Hash)

          agent_id = (raw['agent_id'] || raw[:agent_id]).to_s.strip
          raise ArgumentError, 'candidate agent_id is required' if agent_id.empty?

          languages = raw.key?('languages') ? raw['languages'] : raw[:languages]
          skills = raw.key?('skills') ? raw['skills'] : raw[:skills]
          raise ArgumentError, 'candidate languages must be an Array' unless languages.is_a?(Array)
          raise ArgumentError, 'candidate skills must be an Array' unless skills.is_a?(Array)

          active_load = Integer(raw.key?('active_load') ? raw['active_load'] : raw[:active_load])
          max_capacity = Integer(raw.key?('max_capacity') ? raw['max_capacity'] : raw[:max_capacity])
          raise ArgumentError, 'candidate active_load must be >= 0' if active_load.negative?
          raise ArgumentError, 'candidate max_capacity must be > 0' unless max_capacity.positive?

          {
            'agent_id' => agent_id,
            'languages' => languages.map { |l| l.to_s.strip }.reject(&:empty?).uniq,
            'skills' => skills.map { |s| s.to_s.strip }.reject(&:empty?).uniq,
            'active_load' => active_load,
            'max_capacity' => max_capacity
          }
        end
      end

      def resolve_routing(available:, required_language:, required_skills:, age_priority_boost:, degraded:)
        if available.empty?
          return {
            assigned_agent_id: nil,
            routing_status: 'queued_at_capacity',
            winning_score: nil,
            scored_candidates: []
          }
        end

        if degraded
          winner = available.min_by { |c| [c['active_load'], c['agent_id']] }
          return {
            assigned_agent_id: winner['agent_id'],
            routing_status: 'least_loaded_fallback',
            winning_score: nil,
            scored_candidates: []
          }
        end

        scored = available.map do |c|
          score = score_candidate(c, required_language: required_language, required_skills: required_skills, age_priority_boost: age_priority_boost)
          { 'agent_id' => c['agent_id'], 'active_load' => c['active_load'], 'score' => score }
        end
        winner = scored.max_by { |entry| [entry['score'], -entry['active_load']] }
        {
          assigned_agent_id: winner['agent_id'],
          routing_status: 'assigned',
          winning_score: winner['score'],
          scored_candidates: scored
        }
      end

      def score_candidate(candidate, required_language:, required_skills:, age_priority_boost:)
        lang_bonus = candidate['languages'].any? { |l| l.casecmp?(required_language) } ? 50 : 0
        matched_skills = required_skills.count { |req| candidate['skills'].any? { |s| s.casecmp?(req) } }
        skill_bonus = matched_skills * 20
        capacity_bonus = (candidate['max_capacity'] - candidate['active_load']) * 5
        lang_bonus + skill_bonus + capacity_bonus + age_priority_boost
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/skills-routing-engine',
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
