# frozen_string_literal: true

require 'json'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch2
    # R21-F07: CSAT/NPS Handoff to R22 Surveys
    # Supports idempotent survey handoff creation, deterministic SHA-256 exponential jitter
    # backoff scheduling, per-downstream-target circuit-breaker isolation, checksummed state
    # transitions, optimistic locking, immutable usage ledgering, CloudEvents 1.0 envelopes,
    # and SSE progress streaming.
    class F07CsatNpsHandoff
      FEATURE_ID = 'R21-F07'
      ENTITY_KEY = 'chartwebprem_core_f07_state_f07'
      EVENT_TYPE = 'com.meridian.r21.csat_nps_handoff_to_r22_surveys.v1'
      DEFAULT_TARGET = 'r22_surveys_primary'
      VALID_SURVEY_TYPES = %w[csat nps].freeze
      VALID_STATUSES = %w[queued delivered retrying degraded_fallback].freeze
      ALLOWED_TRANSITIONS = {
        'queued' => %w[queued delivered retrying degraded_fallback].freeze,
        'retrying' => %w[retrying delivered degraded_fallback].freeze,
        'degraded_fallback' => %w[degraded_fallback queued retrying delivered].freeze,
        'delivered' => %w[delivered].freeze
      }.freeze
      DEFAULT_BASE_BACKOFF_MS = 250
      DEFAULT_MAX_BACKOFF_MS = 30_000
      MAX_COMMENT_LENGTH = 2_000

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_handoff(
        tenant_id:,
        actor_id:,
        survey_type:,
        score:,
        conversation_id:,
        target: DEFAULT_TARGET,
        comment: nil,
        metadata: {},
        idempotency_key: nil,
        signing_secret: nil
      )
        guard_rate_limit!(tenant_id)
        normalized_type = normalize_survey_type!(survey_type)
        normalized_score = normalize_score!(normalized_type, score)
        clean_conversation_id = require_non_empty!(conversation_id, 'conversation_id')
        clean_target = require_non_empty!(target, 'target')
        clean_comment = normalize_comment!(comment)
        clean_metadata = metadata.is_a?(Hash) ? metadata : {}

        cb_key = circuit_breaker_key(tenant_id, clean_target)
        degraded = @degraded_registry.degraded?(tenant_id) || @circuit_breaker.open?(cb_key)
        initial_status = degraded ? 'degraded_fallback' : 'queued'
        backoff = degraded ? compute_backoff_schedule(attempt: 1, seed: "#{tenant_id}:#{clean_conversation_id}") : nil

        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          base = {
            'survey_type' => normalized_type,
            'score' => normalized_score,
            'conversation_id' => clean_conversation_id,
            'target' => clean_target,
            'comment' => clean_comment,
            'metadata' => clean_metadata,
            'status' => initial_status,
            'attempt' => degraded ? 1 : 0,
            'degraded_mode' => degraded,
            'fallback_reason' => degraded ? fallback_reason(tenant_id, cb_key) : nil,
            'backoff_schedule' => backoff,
            'transitions' => [
              build_transition(
                from: nil,
                to: initial_status,
                actor_id: actor_id,
                reason: degraded ? 'degraded_or_circuit_open' : 'handoff_queued',
                signing_secret: signing_secret
              )
            ]
          }
          attach_checksums(base, signing_secret: signing_secret)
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
          operation: degraded ? 'handoff_degraded_fallback' : 'handoff_create'
        )
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_handoff(tenant_id:, id:)
        guard_rate_limit!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Handoff #{id} not found" unless record

        record
      end

      def list_handoffs(tenant_id:, limit: 50)
        guard_rate_limit!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_handoff(
        tenant_id:,
        actor_id:,
        id:,
        expected_version:,
        target: nil,
        status: nil,
        score: nil,
        comment: nil,
        metadata: nil,
        attempt: nil,
        signing_secret: nil
      )
        current = get_handoff(tenant_id: tenant_id, id: id)
        current_payload = current[:payload]
        survey_type = payload_val(current_payload, 'survey_type')
        current_status = payload_val(current_payload, 'status').to_s

        new_target = target.nil? ? payload_val(current_payload, 'target').to_s : require_non_empty!(target, 'target')
        new_status = status.nil? ? current_status : validate_transition!(current_status, status.to_s)
        new_score = score.nil? ? payload_val(current_payload, 'score') : normalize_score!(survey_type, score)
        new_comment = comment.nil? ? payload_val(current_payload, 'comment') : normalize_comment!(comment)
        new_metadata = metadata.is_a?(Hash) ? metadata : (payload_val(current_payload, 'metadata') || {})
        new_attempt = attempt.nil? ? payload_val(current_payload, 'attempt').to_i : validate_non_negative_int!(attempt, 'attempt')

        backoff = if %w[retrying degraded_fallback].include?(new_status)
                    compute_backoff_schedule(attempt: [new_attempt, 1].max, seed: "#{tenant_id}:#{id}")
                  end

        updated_payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          transitions = Array(payload_val(current_payload, 'transitions')).dup
          transitions << build_transition(
            from: current_status,
            to: new_status,
            actor_id: actor_id,
            reason: 'handoff_updated',
            signing_secret: signing_secret
          )
          next_payload = {
            'survey_type' => survey_type,
            'score' => new_score,
            'conversation_id' => payload_val(current_payload, 'conversation_id'),
            'target' => new_target,
            'comment' => new_comment,
            'metadata' => new_metadata,
            'status' => new_status,
            'attempt' => new_attempt,
            'degraded_mode' => new_status == 'degraded_fallback',
            'fallback_reason' => new_status == 'degraded_fallback' ? 'manual_or_policy_fallback' : nil,
            'backoff_schedule' => backoff,
            'transitions' => transitions
          }
          attach_checksums(next_payload, signing_secret: signing_secret)
        end

        updated = @repo.update_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          id: id,
          expected_version: expected_version,
          payload: updated_payload,
          status: new_status
        )
        @repo.record_usage(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          actor_id: actor_id,
          units: 1,
          operation: 'handoff_update'
        )
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_handoff(tenant_id:, id:)
        guard_rate_limit!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Handoff #{id} not found" unless deleted

        { deleted: true, id: id.to_s, feature_id: FEATURE_ID }
      end

      def dispatch_handoff(tenant_id:, actor_id:, id:, target: nil, simulate_failure: false, signing_secret: nil)
        current = get_handoff(tenant_id: tenant_id, id: id)
        current_payload = current[:payload]
        effective_target = if target.nil?
                             payload_val(current_payload, 'target').to_s
                           else
                             require_non_empty!(target, 'target')
                           end
        cb_key = circuit_breaker_key(tenant_id, effective_target)
        current_status = payload_val(current_payload, 'status').to_s
        next_attempt = payload_val(current_payload, 'attempt').to_i + 1

        new_status, degraded, reason, backoff, operation = resolve_dispatch_outcome(
          tenant_id: tenant_id,
          id: id,
          cb_key: cb_key,
          next_attempt: next_attempt,
          simulate_failure: simulate_failure
        )

        next_payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          transitions = Array(payload_val(current_payload, 'transitions')).dup
          transitions << build_transition(
            from: current_status,
            to: new_status,
            actor_id: actor_id,
            reason: reason,
            signing_secret: signing_secret
          )
          payload = {
            'survey_type' => payload_val(current_payload, 'survey_type'),
            'score' => payload_val(current_payload, 'score'),
            'conversation_id' => payload_val(current_payload, 'conversation_id'),
            'target' => effective_target,
            'comment' => payload_val(current_payload, 'comment'),
            'metadata' => payload_val(current_payload, 'metadata') || {},
            'status' => new_status,
            'attempt' => next_attempt,
            'degraded_mode' => degraded,
            'fallback_reason' => degraded ? reason : nil,
            'delivered_at' => new_status == 'delivered' ? Time.now.utc.iso8601 : nil,
            'backoff_schedule' => backoff,
            'transitions' => transitions
          }
          attach_checksums(payload, signing_secret: signing_secret)
        end

        updated = @repo.update_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          id: id,
          expected_version: current[:version],
          payload: next_payload,
          status: new_status
        )
        @repo.record_usage(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          actor_id: actor_id,
          units: 1,
          operation: operation
        )
        build_envelope(record: updated, latency_ms: latency_ms, action: 'dispatched')
      end

      def progress_stream(tenant_id:, id:)
        record = get_handoff(tenant_id: tenant_id, id: id)
        payload = record[:payload]
        transitions = Array(payload_val(payload, 'transitions'))
        frames = transitions.each_with_index.map do |transition, idx|
          Chartwebprem::RuntimePrimitives.format_sse(
            event: 'handoff.transition',
            id: "#{record[:id]}-#{idx}",
            data: {
              handoff_id: record[:id],
              step: idx + 1,
              total: transitions.length,
              from: payload_val(transition, 'from'),
              to: payload_val(transition, 'to'),
              reason: payload_val(transition, 'reason'),
              checksum: payload_val(transition, 'checksum')
            }
          )
        end
        frames << Chartwebprem::RuntimePrimitives.format_sse(
          event: 'handoff.status',
          id: "#{record[:id]}-final",
          data: {
            handoff_id: record[:id],
            target: payload_val(payload, 'target'),
            status: payload_val(payload, 'status'),
            attempt: payload_val(payload, 'attempt'),
            degraded_mode: payload_val(payload, 'degraded_mode'),
            state_checksum: payload_val(payload, 'state_checksum')
          }
        )
        frames.join
      end

      def compute_backoff_schedule(attempt:, base_ms: DEFAULT_BASE_BACKOFF_MS, max_ms: DEFAULT_MAX_BACKOFF_MS, seed: FEATURE_ID)
        att = attempt.to_i
        base = base_ms.to_i
        max = max_ms.to_i
        raise ArgumentError, 'attempt must be >= 1' if att < 1
        raise ArgumentError, 'base_ms must be > 0' if base <= 0
        raise ArgumentError, 'max_ms must be >= base_ms' if max < base

        exponent = [att - 1, 30].min
        exponential_ms = [base * (2**exponent), max].min
        digest = Chartwebprem::RuntimePrimitives.sha256_hex("#{seed}:#{att}:#{base}:#{max}")
        jitter_ratio = digest[0, 8].to_i(16) / 4_294_967_296.0
        half = exponential_ms * 0.5
        delay_ms = [(half + (half * jitter_ratio)).round, max].min

        {
          attempt: att,
          base_ms: base,
          max_ms: max,
          exponential_ms: exponential_ms,
          jitter_ratio: jitter_ratio.round(6),
          delay_ms: delay_ms,
          algorithm: 'sha256_deterministic_exponential_jitter'
        }
      end

      def circuit_breaker_key(tenant_id, target)
        "#{tenant_id}:#{target}"
      end

      def total_usage(tenant_id:)
        @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
      end

      private

      def guard_rate_limit!(tenant_id)
        raise Chartwebprem::RuntimePrimitives::RateLimitError, 'Rate limit exceeded' unless @rate_limiter.allow?(tenant_id)
      end

      def resolve_dispatch_outcome(tenant_id:, id:, cb_key:, next_attempt:, simulate_failure:)
        if @degraded_registry.degraded?(tenant_id) || @circuit_breaker.open?(cb_key)
          backoff = compute_backoff_schedule(attempt: next_attempt, seed: "#{tenant_id}:#{id}")
          return ['degraded_fallback', true, fallback_reason(tenant_id, cb_key), backoff, 'handoff_degraded_fallback']
        end

        if simulate_failure
          @circuit_breaker.record_failure(cb_key)
          backoff = compute_backoff_schedule(attempt: next_attempt, seed: "#{tenant_id}:#{id}")
          if @circuit_breaker.open?(cb_key)
            return ['degraded_fallback', true, 'circuit_opened_after_failure', backoff, 'handoff_degraded_fallback']
          end

          return ['retrying', false, 'downstream_transient_failure', backoff, 'handoff_retry']
        end

        @circuit_breaker.record_success(cb_key)
        ['delivered', false, 'downstream_acknowledged', nil, 'handoff_dispatch']
      end

      def fallback_reason(tenant_id, cb_key)
        return 'tenant_degraded_mode' if @degraded_registry.degraded?(tenant_id)
        return 'target_circuit_open' if @circuit_breaker.open?(cb_key)

        'degraded_fallback'
      end

      def normalize_survey_type!(survey_type)
        normalized = survey_type.to_s.strip.downcase
        return normalized if VALID_SURVEY_TYPES.include?(normalized)

        raise ArgumentError, "Invalid survey_type: #{survey_type.inspect}. Expected one of: #{VALID_SURVEY_TYPES.join(', ')}"
      end

      def normalize_score!(survey_type, score)
        raise ArgumentError, 'score must be an Integer' unless score.is_a?(Integer)

        case survey_type
        when 'csat'
          raise ArgumentError, 'CSAT score must be between 1 and 5' unless (1..5).cover?(score)
        when 'nps'
          raise ArgumentError, 'NPS score must be between 0 and 10' unless (0..10).cover?(score)
        else
          raise ArgumentError, "Unsupported survey_type: #{survey_type}"
        end
        score
      end

      def normalize_comment!(comment)
        return nil if comment.nil?

        text = comment.to_s.strip
        raise ArgumentError, "comment exceeds maximum length of #{MAX_COMMENT_LENGTH}" if text.length > MAX_COMMENT_LENGTH

        text
      end

      def require_non_empty!(value, field_name)
        clean = value.to_s.strip
        raise ArgumentError, "#{field_name} is required" if clean.empty?

        clean
      end

      def validate_non_negative_int!(value, field_name)
        int_val = Integer(value)
        raise ArgumentError, "#{field_name} must be >= 0" if int_val.negative?

        int_val
      rescue ArgumentError, TypeError
        raise ArgumentError, "#{field_name} must be a non-negative integer"
      end

      def validate_transition!(from_status, to_status)
        raise ArgumentError, "Invalid status: #{to_status.inspect}" unless VALID_STATUSES.include?(to_status)

        allowed = ALLOWED_TRANSITIONS.fetch(from_status, [])
        return to_status if allowed.include?(to_status)

        raise ArgumentError, "Invalid state transition from #{from_status} to #{to_status}"
      end

      def build_transition(from:, to:, actor_id:, reason:, signing_secret: nil)
        entry = {
          'from' => from,
          'to' => to,
          'actor_id' => actor_id.to_s,
          'reason' => reason.to_s,
          'at' => Time.now.utc.iso8601
        }
        checksum = Chartwebprem::RuntimePrimitives.sha256_hex(entry)
        entry['checksum'] = checksum
        entry['hmac'] = Chartwebprem::RuntimePrimitives.hmac_sha256(signing_secret, checksum) if signing_secret
        entry
      end

      def attach_checksums(payload, signing_secret: nil)
        checksum = Chartwebprem::RuntimePrimitives.sha256_hex(payload)
        result = payload.merge('state_checksum' => checksum)
        result['state_hmac'] = Chartwebprem::RuntimePrimitives.hmac_sha256(signing_secret, checksum) if signing_secret
        result
      end

      def payload_val(hash, key)
        return nil unless hash.is_a?(Hash)

        hash.key?(key.to_s) ? hash[key.to_s] : hash[key.to_sym]
      end

      def build_envelope(record:, latency_ms:, action:)
        payload = record[:payload]
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/csat_nps_handoff',
          subject: record[:id],
          tenant_id: record[:tenant_id],
          data: {
            action: action,
            version: record[:version],
            entity_key: ENTITY_KEY,
            target: payload_val(payload, 'target'),
            status: payload_val(payload, 'status'),
            survey_type: payload_val(payload, 'survey_type'),
            degraded_mode: payload_val(payload, 'degraded_mode')
          }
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
