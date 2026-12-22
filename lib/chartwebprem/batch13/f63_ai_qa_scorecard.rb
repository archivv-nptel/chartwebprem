# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch13
    # R21-F63: 100% Automated AI QA Scorecard & Coaching Rubric
    # Scores tickets across empathy, accuracy, resolution, and compliance weights with
    # harsh-scoring human-calibration safeguards and degraded heuristic-only fallback.
    class F63AiQaScorecard
      FEATURE_ID = 'R21-F63'
      ENTITY_KEY = 'chartwebprem_qa_scorecards_f63'
      EVENT_TYPE = 'com.meridian.r21.100_automated_ai_qa_scorecard_coaching_rubric.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      EMPATHY_WEIGHT = 0.25
      ACCURACY_WEIGHT = 0.30
      RESOLUTION_WEIGHT = 0.25
      COMPLIANCE_WEIGHT = 0.20
      CALIBRATION_THRESHOLD = 60.0

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_scorecard(tenant_id:, actor_id:, ticket_id:, agent_id:, empathy_score:, accuracy_score:,
                           resolution_score:, compliance_score:, human_calibrated: false, idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_scorecard_payload(
            tenant_id: tenant_id,
            ticket_id: ticket_id,
            agent_id: agent_id,
            empathy_score: empathy_score,
            accuracy_score: accuracy_score,
            resolution_score: resolution_score,
            compliance_score: compliance_score,
            human_calibrated: human_calibrated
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
          operation: 'create_scorecard'
        )
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_scorecard(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "QA scorecard #{id} not found" unless record

        record
      end

      def list_scorecards(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_scorecard(tenant_id:, actor_id:, id:, expected_version:, empathy_score: nil, accuracy_score: nil,
                           resolution_score: nil, compliance_score: nil, human_calibrated: nil)
        guard_tenant!(tenant_id)
        existing = get_scorecard(tenant_id: tenant_id, id: id)
        p = existing[:payload]
        updated_payload = build_scorecard_payload(
          tenant_id: tenant_id,
          ticket_id: p['ticket_id'],
          agent_id: p['agent_id'],
          empathy_score: empathy_score.nil? ? p['empathy_score'] : empathy_score,
          accuracy_score: accuracy_score.nil? ? p['accuracy_score'] : accuracy_score,
          resolution_score: resolution_score.nil? ? p['resolution_score'] : resolution_score,
          compliance_score: compliance_score.nil? ? p['compliance_score'] : compliance_score,
          human_calibrated: human_calibrated.nil? ? p['human_calibrated'] : human_calibrated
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
          operation: 'update_scorecard'
        )
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_scorecard(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "QA scorecard #{id} not found" unless deleted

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

      def validate_required_string!(value, field_name)
        str = value.to_s.strip
        raise ArgumentError, "#{field_name} is required" if str.empty?

        str
      end

      def validate_score!(value, field_name)
        raise ArgumentError, "#{field_name} must be between 0 and 100" if value.nil? || value.is_a?(TrueClass) || value.is_a?(FalseClass)

        num = Float(value)
        raise ArgumentError, "#{field_name} must be between 0 and 100" if num.nan? || num.infinite? || num < 0.0 || num > 100.0

        num
      rescue TypeError, ArgumentError
        raise ArgumentError, "#{field_name} must be between 0 and 100"
      end

      def validate_boolean!(value, field_name)
        return value if value.is_a?(TrueClass) || value.is_a?(FalseClass)

        raise ArgumentError, "#{field_name} must be a boolean"
      end

      def build_scorecard_payload(tenant_id:, ticket_id:, agent_id:, empathy_score:, accuracy_score:,
                                  resolution_score:, compliance_score:, human_calibrated:)
        ticket = validate_required_string!(ticket_id, 'ticket_id')
        agent = validate_required_string!(agent_id, 'agent_id')
        empathy = validate_score!(empathy_score, 'empathy_score')
        accuracy = validate_score!(accuracy_score, 'accuracy_score')
        resolution = validate_score!(resolution_score, 'resolution_score')
        compliance = validate_score!(compliance_score, 'compliance_score')
        calibrated = validate_boolean!(human_calibrated, 'human_calibrated')

        overall_score = (
          (empathy * EMPATHY_WEIGHT) +
          (accuracy * ACCURACY_WEIGHT) +
          (resolution * RESOLUTION_WEIGHT) +
          (compliance * COMPLIANCE_WEIGHT)
        ).round(2)
        calibration_required = (overall_score < CALIBRATION_THRESHOLD) && !calibrated
        degraded = @degraded_registry.degraded?(tenant_id)

        {
          'contract_version' => CONTRACT_VERSION,
          'ticket_id' => ticket,
          'agent_id' => agent,
          'empathy_score' => empathy,
          'accuracy_score' => accuracy,
          'resolution_score' => resolution,
          'compliance_score' => compliance,
          'overall_score' => overall_score,
          'human_calibrated' => calibrated,
          'human_calibration_required' => calibration_required,
          'evaluator_mode' => degraded ? 'heuristic_rubric_only' : 'r38_rubric_evaluator',
          'degraded_mode' => degraded
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/ai-qa-scorecard',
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
