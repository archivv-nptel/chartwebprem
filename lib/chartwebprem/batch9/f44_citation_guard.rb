# frozen_string_literal: true

require 'digest'
require 'json'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch9
    # R21-F44: Zero-Hallucination Citation-Locked Reply Guard
    # Validates every claim in a draft reply against verified knowledge-base source IDs,
    # computes faithfulness score and SHA-256 audit digest, and blocks uncited or degraded replies.
    class F44CitationGuard
      FEATURE_ID = 'R21-F44'
      ENTITY_KEY = 'chartwebprem_citation_guarded_replies_f44'
      EVENT_TYPE = 'com.meridian.r21.zero_hallucination_citation_locked_reply_guard.v1'
      CONTRACT_VERSION = 'internal.core.v1'

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def verify_reply(tenant_id:, actor_id:, draft_reply:, claims:, verified_source_ids: [], idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_reply_payload(
            tenant_id: tenant_id,
            draft_reply: draft_reply,
            claims: claims,
            verified_source_ids: verified_source_ids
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'verify_reply')
        build_envelope(record: record, latency_ms: latency_ms, action: 'verified')
      end

      def get_reply(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Guarded reply #{id} not found" unless record

        record
      end

      def list_replies(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_reply(tenant_id:, actor_id:, id:, expected_version:, draft_reply: nil, claims: nil, verified_source_ids: nil)
        guard_tenant!(tenant_id)
        existing = get_reply(tenant_id: tenant_id, id: id)
        p = existing[:payload]
        updated_payload = build_reply_payload(
          tenant_id: tenant_id,
          draft_reply: draft_reply.nil? ? p['draft_reply'] : draft_reply,
          claims: claims.nil? ? p['claims'] : claims,
          verified_source_ids: verified_source_ids.nil? ? p['verified_source_ids'] : verified_source_ids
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_reply')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_reply(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Guarded reply #{id} not found" unless deleted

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

      def build_reply_payload(tenant_id:, draft_reply:, claims:, verified_source_ids:)
        reply_text = draft_reply.to_s.strip
        raise ArgumentError, 'draft_reply must be non-empty' if reply_text.empty?
        raise ArgumentError, 'claims must be a non-empty array' unless claims.is_a?(Array) && !claims.empty?

        verified_ids = Array(verified_source_ids).map { |sid| sid.to_s.strip }.reject(&:empty?).uniq
        normalized_claims = normalize_claims(claims, verified_ids)
        verified_count = normalized_claims.count { |c| c['verified'] }
        unverified_count = normalized_claims.length - verified_count
        faithfulness = (verified_count.to_f / normalized_claims.length).round(4)
        degraded = @degraded_registry.degraded?(tenant_id)
        guard_status = resolve_guard_status(degraded: degraded, unverified_count: unverified_count)

        audit_input = JSON.generate(
          draft_reply: reply_text,
          claims: normalized_claims,
          verified_source_ids: verified_ids.sort
        )

        {
          'contract_version' => CONTRACT_VERSION,
          'draft_reply' => reply_text,
          'claims' => normalized_claims,
          'verified_source_ids' => verified_ids,
          'verified_claims_count' => verified_count,
          'unverified_claims_count' => unverified_count,
          'faithfulness_score' => faithfulness,
          'guard_status' => guard_status,
          'degraded_mode' => degraded,
          'audit_sha256' => Digest::SHA256.hexdigest(audit_input)
        }
      end

      def normalize_claims(claims, verified_ids)
        claims.map do |claim|
          raise ArgumentError, 'each claim must be a hash' unless claim.is_a?(Hash)

          text = (claim['text'] || claim[:text]).to_s.strip
          source_id = (claim['source_id'] || claim[:source_id]).to_s.strip
          raise ArgumentError, 'each claim must include non-empty text' if text.empty?

          {
            'text' => text,
            'source_id' => source_id,
            'verified' => !source_id.empty? && verified_ids.include?(source_id)
          }
        end
      end

      def resolve_guard_status(degraded:, unverified_count:)
        return 'blocked_degraded_mode' if degraded
        return 'approved' if unverified_count.zero?

        'blocked_hallucination'
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/citation-guard',
          subject: record[:id],
          tenant_id: record[:tenant_id],
          data: {
            action: action,
            version: record[:version],
            entity_key: ENTITY_KEY,
            guard_status: record[:payload]['guard_status'],
            faithfulness_score: record[:payload]['faithfulness_score']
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
