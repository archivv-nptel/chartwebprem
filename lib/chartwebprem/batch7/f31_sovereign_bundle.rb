# frozen_string_literal: true

require 'json'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch7
    # R21-F31: Air-Gapped Sovereign Docker/Helm Bundle
    # Validates pinned sha256 container image digests (rejects :latest/unpinned tags),
    # computes canonical SHA-256 GitOps release checksums, tracks < 90s cold-boot SLA,
    # and freezes rollouts in tenant degraded mode.
    class F31SovereignBundle
      FEATURE_ID = 'R21-F31'
      ENTITY_KEY = 'chartwebprem_deployment_release_meta_f31'
      EVENT_TYPE = 'com.meridian.r21.air_gapped_sovereign_docker_helm_bundle.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      MAX_BOOT_SLA_SEC = 90
      PINNED_IMAGE_RE = /\A[a-z0-9._\/-]+@sha256:[0-9a-f]{64}\z/

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_release(tenant_id:, actor_id:, release_version:, images:, boot_time_sec: 45, idempotency_key: nil)
        guard_tenant!(tenant_id)
        if @degraded_registry.degraded?(tenant_id)
          raise Chartwebprem::RuntimePrimitives::CircuitOpenError, 'Rollout frozen in degraded mode'
        end

        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_release_payload(release_version: release_version, images: images, boot_time_sec: boot_time_sec)
        end

        record = @repo.create_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          entity_key: ENTITY_KEY,
          payload: payload,
          actor_id: actor_id,
          idempotency_key: idempotency_key
        )
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_release')
        build_envelope(record: record, latency_ms: latency_ms, action: 'released')
      end

      def get_release(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Release #{id} not found" unless record

        record
      end

      def list_releases(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_release(tenant_id:, actor_id:, id:, expected_version:, boot_time_sec: nil, images: nil)
        guard_tenant!(tenant_id)
        if @degraded_registry.degraded?(tenant_id)
          raise Chartwebprem::RuntimePrimitives::CircuitOpenError, 'Rollout frozen in degraded mode'
        end

        existing = get_release(tenant_id: tenant_id, id: id)
        new_images = images || existing[:payload]['images']
        new_boot = boot_time_sec.nil? ? existing[:payload]['boot_time_sec'] : boot_time_sec
        updated_payload = build_release_payload(
          release_version: existing[:payload]['release_version'],
          images: new_images,
          boot_time_sec: new_boot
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_release')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_release(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Release #{id} not found" unless deleted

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

      def build_release_payload(release_version:, images:, boot_time_sec:)
        version = release_version.to_s.strip
        raise ArgumentError, 'release_version is required' if version.empty?

        img_list = Array(images).map { |i| i.to_s.strip }
        raise ArgumentError, 'images must be non-empty' if img_list.empty?

        img_list.each do |img|
          raise ArgumentError, "Unpinned image rejected for air-gapped sovereignty: #{img}" unless PINNED_IMAGE_RE.match?(img)
        end

        boot = Integer(boot_time_sec)
        raise ArgumentError, 'boot_time_sec must be >= 0' if boot.negative?

        sorted_imgs = img_list.sort
        canonical = JSON.generate({ 'release_version' => version, 'images' => sorted_imgs })
        {
          'contract_version' => CONTRACT_VERSION,
          'release_version' => version,
          'images' => sorted_imgs,
          'air_gapped' => true,
          'boot_time_sec' => boot,
          'sla_met' => boot < MAX_BOOT_SLA_SEC,
          'bundle_sha256' => Chartwebprem::RuntimePrimitives.sha256_hex(canonical)
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/sovereign-bundle',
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
