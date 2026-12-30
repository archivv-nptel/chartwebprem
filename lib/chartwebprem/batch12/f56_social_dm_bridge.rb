# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch12
    # R21-F56: R12 Postiz Bidirectional Social-DM Escalation Bridge
    # Escalates IG/X/TikTok/LinkedIn comments into R21 support tickets while preserving
    # social handles, classifying support-vs-promo intent, and syncing thread lock ownership.
    class F56SocialDmBridge
      FEATURE_ID = 'R21-F56'
      ENTITY_KEY = 'chartwebprem_social_escalations_f56'
      EVENT_TYPE = 'com.meridian.r21.r12_postiz_bidirectional_social_dm_escalation_bridge.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      PLATFORMS = %w[instagram x tiktok linkedin].freeze
      INTENTS = %w[support promo].freeze

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_escalation(tenant_id:, actor_id:, platform:, social_handle:, post_excerpt:,
                            intent_class: 'support', thread_lock_owner: 'r21_support', idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_escalation_payload(
            tenant_id: tenant_id,
            platform: platform,
            social_handle: social_handle,
            post_excerpt: post_excerpt,
            intent_class: intent_class,
            thread_lock_owner: thread_lock_owner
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_escalation')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_escalation(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Social escalation #{id} not found" unless record

        record
      end

      def list_escalations(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_escalation(tenant_id:, actor_id:, id:, expected_version:, thread_lock_owner: nil, intent_class: nil)
        guard_tenant!(tenant_id)
        existing = get_escalation(tenant_id: tenant_id, id: id)
        p = existing[:payload]
        updated_payload = build_escalation_payload(
          tenant_id: tenant_id,
          platform: p['platform'],
          social_handle: p['social_handle'],
          post_excerpt: p['post_excerpt'],
          intent_class: intent_class.nil? ? p['intent_class'] : intent_class,
          thread_lock_owner: thread_lock_owner.nil? ? p['thread_lock_owner'] : thread_lock_owner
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_escalation')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_escalation(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Social escalation #{id} not found" unless deleted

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

      def build_escalation_payload(tenant_id:, platform:, social_handle:, post_excerpt:, intent_class:, thread_lock_owner:)
        plat = platform.to_s.strip
        raise ArgumentError, "Unsupported platform: #{platform}" unless PLATFORMS.include?(plat)

        handle = social_handle.to_s.strip
        raise ArgumentError, 'social_handle is required' if handle.empty?

        excerpt = post_excerpt.to_s.strip
        raise ArgumentError, 'post_excerpt is required' if excerpt.empty?

        intent = intent_class.to_s.strip
        raise ArgumentError, "Unsupported intent_class: #{intent_class}" unless INTENTS.include?(intent)

        owner = thread_lock_owner.to_s.strip
        raise ArgumentError, 'thread_lock_owner is required' if owner.empty?

        degraded = @degraded_registry.degraded?(tenant_id)
        {
          'contract_version' => CONTRACT_VERSION,
          'platform' => plat,
          'social_handle' => handle,
          'post_excerpt' => excerpt,
          'intent_class' => intent,
          'escalated_to_support' => intent == 'support',
          'thread_lock_owner' => owner,
          'sync_mode' => degraded ? 'ingest_only_no_auto_reply' : 'bidirectional_r12_sync',
          'degraded_mode' => degraded
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/social-dm-bridge',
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
