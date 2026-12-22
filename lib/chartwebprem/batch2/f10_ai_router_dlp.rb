# frozen_string_literal: true

require 'json'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch2
    # R21-F10: R38 Unified AI Router & DLP Guardrails
    # Pareto cost-latency-quality model router with tenant-isolated degraded-mode fallback,
    # SHA-256 fingerprinted DLP scanning/redaction/blocking, optimistic locking, idempotency,
    # immutable usage ledger, server-measured routing overhead, and CloudEvents 1.0 envelopes.
    class F10AiRouterDlp
      FEATURE_ID = 'R21-F10'
      ENTITY_KEY = 'chartwebprem_ai_routing_traces_f10'
      EVENT_TYPE = 'com.meridian.r21.r38_unified_ai_router_dlp_guardrails.v1'
      CONTRACT_VERSION = 'contracts.ai.router.openai.v1'

      ALLOWED_DLP_MODES = %w[redact block].freeze
      SSN_PATTERN = /\b\d{3}-\d{2}-\d{4}\b/
      CARD_PATTERN = /\b(?:\d[ -]*?){13,19}\b/
      EMAIL_PATTERN = /\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b/
      API_KEY_PATTERNS = [
        /sk-[A-Za-z0-9_-]{8,}/,
        /ghp_[A-Za-z0-9]{16,}/,
        /AKIA[0-9A-Z]{16}/,
        /\bBearer\s+[A-Za-z0-9._\-]{16,}/
      ].freeze

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_route_policy(
        tenant_id:,
        actor_id:,
        name:,
        candidates:,
        max_cost_per_1k: nil,
        max_latency_ms: nil,
        min_quality: nil,
        dlp_mode: 'redact',
        idempotency_key: nil
      )
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_policy_payload(
            name: name,
            candidates: candidates,
            max_cost_per_1k: max_cost_per_1k,
            max_latency_ms: max_latency_ms,
            min_quality: min_quality,
            dlp_mode: dlp_mode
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
          operation: 'policy_create'
        )
        build_envelope(record: record, latency_ms: latency_ms, action: 'policy_created')
      end

      def get_route_policy(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Route policy #{id} not found" unless record

        record
      end

      def list_route_policies(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_route_policy(
        tenant_id:,
        actor_id:,
        id:,
        expected_version:,
        name:,
        candidates:,
        max_cost_per_1k: nil,
        max_latency_ms: nil,
        min_quality: nil,
        dlp_mode: 'redact'
      )
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_policy_payload(
            name: name,
            candidates: candidates,
            max_cost_per_1k: max_cost_per_1k,
            max_latency_ms: max_latency_ms,
            min_quality: min_quality,
            dlp_mode: dlp_mode
          )
        end

        updated = @repo.update_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          id: id,
          expected_version: expected_version,
          payload: payload
        )
        @repo.record_usage(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          actor_id: actor_id,
          units: 1,
          operation: 'policy_update'
        )
        build_envelope(record: updated, latency_ms: latency_ms, action: 'policy_updated')
      end

      def delete_route_policy(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Route policy #{id} not found" unless deleted

        { deleted: true, id: id.to_s, feature_id: FEATURE_ID }
      end

      def route_request(
        tenant_id:,
        actor_id:,
        prompt:,
        policy_id: nil,
        candidates: nil,
        max_cost_per_1k: nil,
        max_latency_ms: nil,
        min_quality: nil,
        dlp_mode: nil,
        idempotency_key: nil
      )
        guard_tenant!(tenant_id)
        trace_payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          policy_data = resolve_policy_data(
            tenant_id: tenant_id,
            policy_id: policy_id,
            candidates: candidates,
            max_cost_per_1k: max_cost_per_1k,
            max_latency_ms: max_latency_ms,
            min_quality: min_quality,
            dlp_mode: dlp_mode
          )
          dlp_result = scan_and_enforce_dlp(text: prompt.to_s, dlp_mode: policy_data[:dlp_mode])
          degraded = @degraded_registry.degraded?(tenant_id)
          routing = select_route(
            candidates: policy_data[:candidates],
            max_cost_per_1k: policy_data[:max_cost_per_1k],
            max_latency_ms: policy_data[:max_latency_ms],
            min_quality: policy_data[:min_quality],
            degraded: degraded
          )
          {
            'kind' => 'route_trace',
            'contract_version' => CONTRACT_VERSION,
            'policy_id' => policy_id&.to_s,
            'selected_model' => routing[:selected],
            'pareto_frontier' => routing[:pareto_frontier],
            'eliminated_models' => routing[:eliminated],
            'degraded_mode' => degraded,
            'dlp_mode' => policy_data[:dlp_mode],
            'dlp_findings' => dlp_result[:findings],
            'sanitized_prompt' => dlp_result[:sanitized_text],
            'prompt_sha256' => Chartwebprem::RuntimePrimitives.sha256_hex(prompt.to_s)
          }
        end

        trace_payload['router_overhead_ms'] = latency_ms
        record = @repo.create_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          entity_key: ENTITY_KEY,
          payload: trace_payload,
          actor_id: actor_id,
          idempotency_key: idempotency_key
        )
        @repo.record_usage(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          actor_id: actor_id,
          units: 1,
          operation: 'route_request'
        )
        build_envelope(record: record, latency_ms: latency_ms, action: 'request_routed')
      end

      def total_usage(tenant_id:)
        @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
      end

      private

      def guard_tenant!(tenant_id)
        raise Chartwebprem::RuntimePrimitives::RateLimitError, 'Rate limit exceeded' unless @rate_limiter.allow?(tenant_id)
        raise Chartwebprem::RuntimePrimitives::CircuitOpenError, 'Circuit breaker open' if @circuit_breaker.open?(tenant_id)
      end

      def build_policy_payload(name:, candidates:, max_cost_per_1k:, max_latency_ms:, min_quality:, dlp_mode:)
        clean_name = name.to_s.strip
        raise Chartwebprem::RuntimePrimitives::ValidationError, 'Policy name is required' if clean_name.empty?

        mode = normalize_dlp_mode(dlp_mode)
        normalized_candidates = normalize_candidates(candidates)
        {
          'kind' => 'route_policy',
          'contract_version' => CONTRACT_VERSION,
          'name' => clean_name,
          'candidates' => normalized_candidates,
          'max_cost_per_1k' => max_cost_per_1k&.to_f,
          'max_latency_ms' => max_latency_ms&.to_f,
          'min_quality' => min_quality&.to_f,
          'dlp_mode' => mode
        }
      end

      def resolve_policy_data(tenant_id:, policy_id:, candidates:, max_cost_per_1k:, max_latency_ms:, min_quality:, dlp_mode:)
        base = if policy_id && !policy_id.to_s.strip.empty?
                 record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: policy_id)
                 raise Chartwebprem::RuntimePrimitives::NotFoundError, "Route policy #{policy_id} not found" unless record

                 record[:payload]
               else
                 {}
               end

        resolved_candidates = candidates || base['candidates'] || base[:candidates]
        {
          candidates: normalize_candidates(resolved_candidates),
          max_cost_per_1k: resolve_optional_float(max_cost_per_1k, base['max_cost_per_1k'] || base[:max_cost_per_1k]),
          max_latency_ms: resolve_optional_float(max_latency_ms, base['max_latency_ms'] || base[:max_latency_ms]),
          min_quality: resolve_optional_float(min_quality, base['min_quality'] || base[:min_quality]),
          dlp_mode: normalize_dlp_mode(dlp_mode || base['dlp_mode'] || base[:dlp_mode] || 'redact')
        }
      end

      def resolve_optional_float(primary, fallback)
        value = primary.nil? ? fallback : primary
        value.nil? ? nil : value.to_f
      end

      def normalize_dlp_mode(dlp_mode)
        mode = (dlp_mode || 'redact').to_s.strip.downcase
        return mode if ALLOWED_DLP_MODES.include?(mode)

        raise Chartwebprem::RuntimePrimitives::ValidationError, "Unsupported dlp_mode: #{mode}"
      end

      def normalize_candidates(candidates)
        unless candidates.is_a?(Array) && !candidates.empty?
          raise Chartwebprem::RuntimePrimitives::ValidationError, 'candidates must be a non-empty Array'
        end

        candidates.map do |item|
          id = (item[:id] || item['id']).to_s.strip
          raise Chartwebprem::RuntimePrimitives::ValidationError, 'Each candidate must have an id' if id.empty?

          {
            'id' => id,
            'cost_per_1k' => Float(item[:cost_per_1k] || item['cost_per_1k']),
            'latency_ms' => Float(item[:latency_ms] || item['latency_ms']),
            'quality_score' => Float(item[:quality_score] || item['quality_score'])
          }
        rescue ArgumentError, TypeError
          raise Chartwebprem::RuntimePrimitives::ValidationError, "Invalid numeric metrics for candidate #{id}"
        end
      end

      def select_route(candidates:, max_cost_per_1k:, max_latency_ms:, min_quality:, degraded:)
        compliant = candidates.select do |c|
          (max_cost_per_1k.nil? || c['cost_per_1k'] <= max_cost_per_1k) &&
            (max_latency_ms.nil? || c['latency_ms'] <= max_latency_ms) &&
            (min_quality.nil? || c['quality_score'] >= min_quality)
        end
        if compliant.empty?
          raise Chartwebprem::RuntimePrimitives::ValidationError, 'No candidate model satisfies tenant constraints'
        end

        frontier = compute_pareto_frontier(compliant)
        frontier_ids = frontier.map { |c| c['id'] }
        eliminated = compliant.reject { |c| frontier_ids.include?(c['id']) }

        selected = if degraded
                     compliant.min_by { |c| [c['latency_ms'], c['cost_per_1k'], -c['quality_score'], c['id']] }
                   else
                     pick_optimal_from_frontier(frontier)
                   end

        { selected: selected, pareto_frontier: frontier, eliminated: eliminated }
      end

      def compute_pareto_frontier(candidates)
        candidates.reject do |candidate|
          candidates.any? { |other| dominates?(other, candidate) }
        end
      end

      def dominates?(other, candidate)
        return false if other['id'] == candidate['id']

        no_worse = other['cost_per_1k'] <= candidate['cost_per_1k'] &&
                   other['latency_ms'] <= candidate['latency_ms'] &&
                   other['quality_score'] >= candidate['quality_score']
        strictly_better = other['cost_per_1k'] < candidate['cost_per_1k'] ||
                          other['latency_ms'] < candidate['latency_ms'] ||
                          other['quality_score'] > candidate['quality_score']
        no_worse && strictly_better
      end

      def pick_optimal_from_frontier(frontier)
        return frontier.first if frontier.length == 1

        max_cost = frontier.map { |c| c['cost_per_1k'] }.max.to_f
        min_cost = frontier.map { |c| c['cost_per_1k'] }.min.to_f
        max_lat = frontier.map { |c| c['latency_ms'] }.max.to_f
        min_lat = frontier.map { |c| c['latency_ms'] }.min.to_f
        max_qual = frontier.map { |c| c['quality_score'] }.max.to_f
        min_qual = frontier.map { |c| c['quality_score'] }.min.to_f

        frontier.max_by do |c|
          cost_score = normalize_min(c['cost_per_1k'], min_cost, max_cost)
          lat_score = normalize_min(c['latency_ms'], min_lat, max_lat)
          qual_score = normalize_max(c['quality_score'], min_qual, max_qual)
          composite = (0.55 * qual_score) + (0.25 * cost_score) + (0.20 * lat_score)
          [composite, c['quality_score'], -c['cost_per_1k'], -c['latency_ms']]
        end
      end

      def normalize_min(value, min_val, max_val)
        return 1.0 if (max_val - min_val).zero?

        (max_val - value) / (max_val - min_val)
      end

      def normalize_max(value, min_val, max_val)
        return 1.0 if (max_val - min_val).zero?

        (value - min_val) / (max_val - min_val)
      end

      def scan_and_enforce_dlp(text:, dlp_mode:)
        findings = []
        sanitized = text.dup

        API_KEY_PATTERNS.each do |pattern|
          sanitized = redact_matches(sanitized, pattern, 'API_KEY', findings)
        end
        sanitized = redact_matches(sanitized, SSN_PATTERN, 'SSN', findings)
        sanitized = redact_luhn_cards(sanitized, findings)
        sanitized = redact_matches(sanitized, EMAIL_PATTERN, 'EMAIL', findings)

        if dlp_mode == 'block' && !findings.empty?
          types = findings.map { |f| f['type'] }.uniq.join(', ')
          raise Chartwebprem::RuntimePrimitives::ValidationError, "DLP blocked sensitive payload (#{types})"
        end

        { sanitized_text: sanitized, findings: findings }
      end

      def redact_matches(text, pattern, type, findings)
        text.gsub(pattern) do |match|
          fp = Chartwebprem::RuntimePrimitives.sha256_hex(match)[0, 12]
          findings << { 'type' => type, 'sha256_prefix' => fp }
          "[REDACTED:#{type}:#{fp}]"
        end
      end

      def redact_luhn_cards(text, findings)
        text.gsub(CARD_PATTERN) do |match|
          digits = match.gsub(/\D/, '')
          if digits.length.between?(13, 19) && luhn_valid?(digits)
            fp = Chartwebprem::RuntimePrimitives.sha256_hex(match)[0, 12]
            findings << { 'type' => 'CREDIT_CARD', 'sha256_prefix' => fp }
            "[REDACTED:CREDIT_CARD:#{fp}]"
          else
            match
          end
        end
      end

      def luhn_valid?(digits)
        sum = 0
        digits.chars.reverse.each_with_index do |ch, idx|
          n = ch.to_i
          if idx.odd?
            n *= 2
            n -= 9 if n > 9
          end
          sum += n
        end
        (sum % 10).zero?
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/ai_router_dlp',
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
