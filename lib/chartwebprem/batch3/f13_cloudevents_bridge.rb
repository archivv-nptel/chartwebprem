# frozen_string_literal: true

require 'json'
require 'openssl'
require 'uri'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch3
    # R21-F13: R03 CloudEvents & Durable Workflow Bridge
    # Transactional outbox emitting strict CloudEvents 1.0 envelopes with SHA-256
    # payload digests, HMAC-SHA256 webhook signatures, HTTPS-only target validation,
    # polling/ack/dead-letter transitions, degraded-mode buffering, and SSE streaming.
    class F13CloudeventsBridge
      FEATURE_ID = 'R21-F13'
      ENTITY_KEY = 'chartwebprem_cloudevents_outbox_f13'
      EVENT_TYPE = 'com.meridian.r21.r03_cloudevents_durable_workflow_bridge.v1'
      CONTRACT_VERSION = 'contracts.workflow.cloudevents.v1'
      EVENT_SOURCE = '/api/v2/chartwebprem/cloudevents-bridge'
      DEFAULT_MAX_ATTEMPTS = 5
      POLLABLE_STATUSES = %w[pending retrying queued_degraded].freeze

      def initialize(repo:, signing_secret_provider: nil, circuit_breaker: nil,
                     rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @signing_secret_provider = signing_secret_provider || -> { ENV['CHARTWEBPREM_SIGNING_SECRET'].to_s }
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def enqueue_event(tenant_id:, actor_id:, target_url:, subject:, event_type: EVENT_TYPE,
                        data: {}, max_attempts: DEFAULT_MAX_ATTEMPTS, idempotency_key: nil)
        guard_tenant!(tenant_id)
        clean_url = validate_target_url!(target_url)
        raise ArgumentError, 'subject is required' if subject.to_s.strip.empty?
        raise ArgumentError, 'max_attempts must be positive' unless max_attempts.to_i.positive?

        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_outbox_payload(
            tenant_id: tenant_id,
            target_url: clean_url,
            subject: subject,
            event_type: event_type,
            data: data,
            max_attempts: max_attempts.to_i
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
          tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id,
          units: 1, operation: 'enqueue'
        )
        build_response(record: record, latency_ms: latency_ms, action: 'enqueued')
      end

      def get_event(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Outbox event #{id} not found" unless record

        record
      end

      def list_events(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def poll_outbox(tenant_id:, limit: 25)
        guard_tenant!(tenant_id)
        max_rows = [limit.to_i, 1].max
        rows = @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: [max_rows * 4, 200].max)
        rows.select { |row| POLLABLE_STATUSES.include?(row[:payload]['delivery_status'].to_s) }
            .sort_by { |row| [row[:created_at].to_s, row[:id].to_s] }
            .first(max_rows)
      end

      def acknowledge_delivery(tenant_id:, actor_id:, id:, expected_version:)
        guard_tenant!(tenant_id)
        existing = get_event(tenant_id: tenant_id, id: id)
        updated, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          new_payload = existing[:payload].merge(
            'delivery_status' => 'delivered',
            'delivered_at' => Time.now.utc.iso8601,
            'last_error' => nil
          )
          @repo.update_state(
            tenant_id: tenant_id,
            feature_id: FEATURE_ID,
            id: id,
            expected_version: expected_version,
            payload: new_payload,
            status: 'delivered'
          )
        end
        @circuit_breaker.record_success(tenant_id)
        @repo.record_usage(
          tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id,
          units: 1, operation: 'ack'
        )
        build_response(record: updated, latency_ms: latency_ms, action: 'delivered')
      end

      def record_failure(tenant_id:, actor_id:, id:, expected_version:, error_message:)
        guard_tenant!(tenant_id)
        existing = get_event(tenant_id: tenant_id, id: id)
        attempts = existing[:payload]['attempts'].to_i + 1
        max_attempts = existing[:payload].fetch('max_attempts', DEFAULT_MAX_ATTEMPTS).to_i
        next_status = attempts >= max_attempts ? 'dead_letter' : 'retrying'

        updated, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          new_payload = existing[:payload].merge(
            'attempts' => attempts,
            'delivery_status' => next_status,
            'last_error' => error_message.to_s
          )
          @repo.update_state(
            tenant_id: tenant_id,
            feature_id: FEATURE_ID,
            id: id,
            expected_version: expected_version,
            payload: new_payload,
            status: next_status
          )
        end
        @circuit_breaker.record_failure(tenant_id)
        @repo.record_usage(
          tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id,
          units: 1, operation: 'failure'
        )
        build_response(record: updated, latency_ms: latency_ms, action: next_status)
      end

      def update_event(tenant_id:, actor_id:, id:, expected_version:,
                       target_url: nil, data: nil, max_attempts: nil, status: nil)
        guard_tenant!(tenant_id)
        existing = get_event(tenant_id: tenant_id, id: id)
        updated, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          new_payload = merge_event_payload(
            existing[:payload],
            target_url: target_url,
            data: data,
            max_attempts: max_attempts,
            status: status
          )
          @repo.update_state(
            tenant_id: tenant_id,
            feature_id: FEATURE_ID,
            id: id,
            expected_version: expected_version,
            payload: new_payload,
            status: status || existing[:status]
          )
        end
        @repo.record_usage(
          tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id,
          units: 1, operation: 'update'
        )
        build_response(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_event(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Outbox event #{id} not found" unless deleted

        { deleted: true, id: id.to_s, feature_id: FEATURE_ID }
      end

      def outbox_stream(tenant_id:, id:)
        record = get_event(tenant_id: tenant_id, id: id)
        stages = %w[enqueued signed polled delivery_state]
        stages.each_with_index.map do |stage, idx|
          Chartwebprem::RuntimePrimitives.format_sse(
            event: 'cloudevents_outbox.status',
            id: "#{record[:id]}-#{idx}",
            data: {
              event_id: record[:id],
              stage: stage,
              delivery_status: record[:payload]['delivery_status'],
              attempts: record[:payload]['attempts'],
              step: idx + 1,
              total: stages.length
            }
          )
        end.join
      end

      def verify_signature(event_envelope:, payload_digest:, signature_256:)
        expected = sign_payload(event_id: event_envelope['id'], payload_digest: payload_digest)
        candidate = signature_256.to_s
        return false unless expected.bytesize == candidate.bytesize

        OpenSSL.secure_compare(expected, candidate)
      end

      def total_usage(tenant_id:)
        @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
      end

      private

      def guard_tenant!(tenant_id)
        raise Chartwebprem::RuntimePrimitives::RateLimitError, 'Rate limit exceeded' unless @rate_limiter.allow?(tenant_id)
        raise Chartwebprem::RuntimePrimitives::CircuitOpenError, 'Circuit breaker open' if @circuit_breaker.open?(tenant_id)
      end

      def signing_secret!
        secret = @signing_secret_provider.call.to_s
        raise ArgumentError, 'CHARTWEBPREM_SIGNING_SECRET must be at least 32 bytes' if secret.bytesize < 32

        secret
      end

      def validate_target_url!(target_url)
        raw = target_url.to_s.strip
        raise ArgumentError, 'target_url is required' if raw.empty?

        uri = URI.parse(raw)
        unless uri.is_a?(URI::HTTPS) && !uri.host.to_s.empty?
          raise ArgumentError, "Webhook target_url must use https:// (got #{uri.scheme.inspect})"
        end

        uri.to_s
      rescue URI::InvalidURIError => e
        raise ArgumentError, "Invalid webhook target_url: #{e.message}"
      end

      def sign_payload(event_id:, payload_digest:)
        Chartwebprem::RuntimePrimitives.hmac_sha256(signing_secret!, "#{event_id}.#{payload_digest}")
      end

      def build_outbox_payload(tenant_id:, target_url:, subject:, event_type:, data:, max_attempts:)
        degraded = @degraded_registry.degraded?(tenant_id)
        envelope = Chartwebprem::RuntimePrimitives.cloud_event(
          type: event_type.to_s.strip.empty? ? EVENT_TYPE : event_type.to_s.strip,
          source: EVENT_SOURCE,
          subject: subject,
          tenant_id: tenant_id,
          data: data
        )
        payload_digest = Chartwebprem::RuntimePrimitives.sha256_hex(envelope)
        signature = sign_payload(event_id: envelope['id'], payload_digest: payload_digest)

        {
          'contract_version' => CONTRACT_VERSION,
          'target_url' => target_url,
          'cloudevent' => envelope,
          'payload_digest' => payload_digest,
          'signature_256' => signature,
          'delivery_status' => degraded ? 'queued_degraded' : 'pending',
          'degraded_mode' => degraded,
          'attempts' => 0,
          'max_attempts' => max_attempts,
          'last_error' => nil
        }
      end

      def merge_event_payload(current, target_url:, data:, max_attempts:, status:)
        updated = current.dup
        updated['target_url'] = validate_target_url!(target_url) unless target_url.nil?
        unless max_attempts.nil?
          raise ArgumentError, 'max_attempts must be positive' unless max_attempts.to_i.positive?

          updated['max_attempts'] = max_attempts.to_i
        end
        unless data.nil?
          envelope = current['cloudevent'].merge('data' => data)
          digest = Chartwebprem::RuntimePrimitives.sha256_hex(envelope)
          updated['cloudevent'] = envelope
          updated['payload_digest'] = digest
          updated['signature_256'] = sign_payload(event_id: envelope['id'], payload_digest: digest)
        end
        updated['delivery_status'] = status.to_s unless status.nil?
        updated
      end

      def build_response(record:, latency_ms:, action:)
        payload = record[:payload]
        {
          feature_id: FEATURE_ID,
          entity_key: ENTITY_KEY,
          contract_version: CONTRACT_VERSION,
          action: action,
          record: record,
          event: payload['cloudevent'],
          payload_digest: payload['payload_digest'],
          signature_256: payload['signature_256'],
          delivery_status: payload['delivery_status'],
          degraded_mode: payload['degraded_mode'],
          latency_ms: latency_ms
        }
      end
    end
  end
end
