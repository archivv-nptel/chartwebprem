# frozen_string_literal: true

require 'digest'
require 'json'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch10
    # R21-F49: Multiplayer Agent Collision-Lock & Live Co-Drafting
    # Ticket reply collision lock with heartbeat TTL, stale-lock takeover,
    # SHA-256 draft digest, and degraded-mode advisory_lock_only fallback.
    class F49CollisionLock
      FEATURE_ID = 'R21-F49'
      ENTITY_KEY = 'chartwebprem_collision_locks_f49'
      EVENT_TYPE = 'com.meridian.r21.multiplayer_agent_collision_lock_live_co_drafting.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      DEFAULT_TTL_SECONDS = 15

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def acquire_lock(tenant_id:, actor_id:, ticket_id:, lock_holder_id: nil, draft_text: '',
                       heartbeat_ttl_seconds: DEFAULT_TTL_SECONDS, now_epoch: nil, idempotency_key: nil)
        guard_tenant!(tenant_id)
        holder = lock_holder_id.nil? ? actor_id.to_s : lock_holder_id.to_s
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_lock_payload(
            tenant_id: tenant_id,
            ticket_id: ticket_id,
            lock_holder_id: holder,
            draft_text: draft_text,
            heartbeat_ttl_seconds: heartbeat_ttl_seconds,
            now_epoch: now_epoch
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'acquire_lock')
        build_envelope(record: record, latency_ms: latency_ms, action: 'acquired')
      end

      def get_lock(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Collision lock #{id} not found" unless record

        record
      end

      def list_locks(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_lock(tenant_id:, actor_id:, id:, expected_version:, draft_text:, now_epoch: nil, heartbeat_ttl_seconds: nil)
        guard_tenant!(tenant_id)
        existing = get_lock(tenant_id: tenant_id, id: id)
        p = existing[:payload]
        now = now_epoch.nil? ? Time.now.to_i : Integer(now_epoch)

        if p['lock_holder_id'] != actor_id.to_s && now < p['expires_at_epoch'].to_i
          raise Chartwebprem::RuntimePrimitives::ConflictError, 'Ticket reply lock held by another active agent'
        end

        ttl = heartbeat_ttl_seconds.nil? ? p['heartbeat_ttl_seconds'].to_i : heartbeat_ttl_seconds
        updated_payload = build_lock_payload(
          tenant_id: tenant_id,
          ticket_id: p['ticket_id'],
          lock_holder_id: actor_id.to_s,
          draft_text: draft_text,
          heartbeat_ttl_seconds: ttl,
          now_epoch: now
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_lock')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def release_lock(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Collision lock #{id} not found" unless deleted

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

      def build_lock_payload(tenant_id:, ticket_id:, lock_holder_id:, draft_text:, heartbeat_ttl_seconds:, now_epoch:)
        tkt = ticket_id.to_s.strip
        raise ArgumentError, 'ticket_id is required' if tkt.empty?

        holder = lock_holder_id.to_s.strip
        raise ArgumentError, 'lock_holder_id is required' if holder.empty?

        ttl = Integer(heartbeat_ttl_seconds)
        raise ArgumentError, 'heartbeat_ttl_seconds must be between 5 and 120' unless (5..120).cover?(ttl)

        now = now_epoch.nil? ? Time.now.to_i : Integer(now_epoch)
        draft = draft_text.to_s
        degraded = @degraded_registry.degraded?(tenant_id)
        lock_mode = degraded ? 'advisory_lock_only' : 'strict_collision_lock'

        {
          'contract_version' => CONTRACT_VERSION,
          'ticket_id' => tkt,
          'lock_holder_id' => holder,
          'draft_text' => draft,
          'draft_sha256' => Digest::SHA256.hexdigest(draft),
          'heartbeat_ttl_seconds' => ttl,
          'acquired_at_epoch' => now,
          'expires_at_epoch' => now + ttl,
          'lock_mode' => lock_mode,
          'degraded_mode' => degraded
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/collision-lock',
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
