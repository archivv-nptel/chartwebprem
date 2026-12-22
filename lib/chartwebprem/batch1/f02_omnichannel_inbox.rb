# frozen_string_literal: true

require 'digest'
require 'json'
require 'openssl'
require 'securerandom'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch1
    # R21-F02: Omnichannel Unified Inbox (Web / WhatsApp / Email).
    # Zero-copy chunked streaming ingestion with SHA-256 integrity verification,
    # adaptive worker backpressure, optimistic locking, immutable usage ledger,
    # per-tenant circuit breaking/rate limiting/degraded mode, CloudEvents 1.0, and SSE.
    class F02OmnichannelInbox
      FEATURE_ID = 'r21_f02'
      ENTITY_KEY = 'chartwebprem_core_f02_state_f02'
      EVENT_TYPE = 'com.meridian.r21.omnichannel_unified_inbox_web_wa_email.v1'
      EVENT_SOURCE = '/api/v2/chartwebprem/omnichannel_inbox'
      SLA_P95_MS = 650.0

      ALLOWED_CHANNELS = %w[web whatsapp email].freeze
      DEFAULT_MAX_INFLIGHT = 64
      DEFAULT_BATCH_SIZE = 16
      DEFAULT_CHUNK_BYTES = 16_384
      MAX_PAYLOAD_BYTES = 1_048_576

      attr_reader :max_inflight, :batch_size, :chunk_bytes

      def initialize(
        repo:,
        circuit_breaker: nil,
        rate_limiter: nil,
        degraded_registry: nil,
        max_inflight: DEFAULT_MAX_INFLIGHT,
        batch_size: DEFAULT_BATCH_SIZE,
        chunk_bytes: DEFAULT_CHUNK_BYTES
      )
        raise ArgumentError, 'repo must be provided' if repo.nil?
        raise ArgumentError, 'max_inflight must be >= 1' if max_inflight.to_i < 1
        raise ArgumentError, 'batch_size must be >= 1' if batch_size.to_i < 1
        raise ArgumentError, 'chunk_bytes must be >= 64' if chunk_bytes.to_i < 64

        @repo = repo
        @circuit_breaker = circuit_breaker || RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || RuntimePrimitives::TenantDegradedRegistry.new
        @max_inflight = max_inflight.to_i
        @batch_size = batch_size.to_i
        @chunk_bytes = chunk_bytes.to_i
        @inflight_mutex = Mutex.new
        @inflight_count = 0
      end

      def inflight_count
        @inflight_mutex.synchronize { @inflight_count }
      end

      def create_message(
        tenant_id:, actor_id:, channel:, body:, sender: nil, thread_id: nil,
        metadata: {}, expected_sha256: nil, idempotency_key: nil, signing_secret: nil
      )
        enforce_runtime_guards!(tenant_id)
        norm_channel = validate_channel!(channel)
        with_backpressure do
          ingestion = ingest_chunked(body: body, expected_sha256: expected_sha256)
          nonce = SecureRandom.uuid
          payload = build_payload(norm_channel, body, sender, thread_id, metadata, ingestion, tenant_id, nonce)
          record = persist_message(tenant_id, actor_id, payload, idempotency_key)
          replayed = replayed_record?(record, nonce)
          finalize_create(tenant_id, actor_id, record, replayed, ingestion, signing_secret)
        end
      rescue RuntimePrimitives::ValidationError, RuntimePrimitives::RateLimitError,
             RuntimePrimitives::CircuitOpenError, ArgumentError
        raise
      rescue StandardError
        @circuit_breaker.record_failure(tenant_id)
        raise
      end

      def get_message(tenant_id:, id:)
        enforce_runtime_guards!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise RuntimePrimitives::NotFoundError, "Message #{id} not found" unless record

        record
      end

      def list_messages(tenant_id:, channel: nil, limit: 50)
        enforce_runtime_guards!(tenant_id)
        records = @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
        return records if channel.nil? || channel.to_s.strip.empty?

        norm_channel = validate_channel!(channel)
        records.select { |rec| rec[:payload]['channel'].to_s == norm_channel }
      end

      def update_message(
        tenant_id:, actor_id:, id:, expected_version:, body: nil, status: nil,
        metadata: nil, expected_sha256: nil, signing_secret: nil
      )
        enforce_runtime_guards!(tenant_id)
        current = get_message(tenant_id: tenant_id, id: id)
        merged = merge_update_payload(current[:payload], body, metadata, expected_sha256)
        updated = @repo.update_state(
          tenant_id: tenant_id, feature_id: FEATURE_ID, id: id,
          expected_version: expected_version, payload: merged, status: status
        )
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id,
                           units: 1, operation: 'update_message')
        append_audit_if_signed(tenant_id, actor_id, 'update_message', { id: updated[:id] }, signing_secret)
        event = build_event(tenant_id, updated[:id], 'updated', updated)
        { record: updated, event: event, sla_p95_ms: SLA_P95_MS }
      end

      def delete_message(tenant_id:, actor_id:, id:, signing_secret: nil)
        enforce_runtime_guards!(tenant_id)
        get_message(tenant_id: tenant_id, id: id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        append_audit_if_signed(tenant_id, actor_id, 'delete_message', { id: id.to_s }, signing_secret)
        usage_total = @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
        data = { id: id.to_s, deleted: deleted, usage_refunded: false, usage_total: usage_total }
        event = RuntimePrimitives.cloud_event(
          type: EVENT_TYPE, source: EVENT_SOURCE, subject: "message:#{id}:deleted",
          tenant_id: tenant_id, data: data
        )
        data.merge(event: event, sla_p95_ms: SLA_P95_MS)
      end

      def stream_events(tenant_id:, limit: 20)
        records = list_messages(tenant_id: tenant_id, limit: limit)
        frames = records.map do |rec|
          ev = build_event(tenant_id, rec[:id], 'snapshot', rec)
          RuntimePrimitives.format_sse(event: 'message.progress', data: ev, id: ev['id'])
        end
        done = { tenant_id: tenant_id.to_s, count: records.length, sla_p95_ms: SLA_P95_MS }
        frames << RuntimePrimitives.format_sse(event: 'stream.complete', data: done)
        frames.join
      end

      def total_usage(tenant_id:)
        @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
      end

      def set_degraded(tenant_id:, enabled:)
        @degraded_registry.set(tenant_id, enabled)
      end

      def degraded?(tenant_id:)
        @degraded_registry.degraded?(tenant_id)
      end

      # Zero-copy chunked streaming SHA-256 verification using String#byteslice.
      def ingest_chunked(body:, expected_sha256: nil)
        raw = body.to_s
        byte_size = raw.bytesize
        raise RuntimePrimitives::ValidationError, 'Message body cannot be empty' if byte_size.zero?
        raise RuntimePrimitives::ValidationError, "Payload exceeds #{MAX_PAYLOAD_BYTES} bytes" if byte_size > MAX_PAYLOAD_BYTES

        digest, chunks = stream_sha256_chunks(raw, byte_size)
        verify_checksum!(digest, expected_sha256)
        { sha256: digest, bytes: byte_size, chunks: chunks, batch_size: @batch_size }
      end

      private

      def stream_sha256_chunks(raw, byte_size)
        hasher = Digest::SHA256.new
        offset = 0
        chunks = 0
        while offset < byte_size
          hasher.update(raw.byteslice(offset, @chunk_bytes))
          offset += @chunk_bytes
          chunks += 1
        end
        [hasher.hexdigest, chunks]
      end

      def verify_checksum!(actual, expected)
        target = expected.to_s.strip.downcase
        return if target.empty?

        valid = actual.bytesize == target.bytesize && OpenSSL.fixed_length_secure_compare(actual, target)
        raise ArgumentError, "Payload SHA-256 checksum mismatch: expected #{target}, got #{actual}" unless valid
      end

      def enforce_runtime_guards!(tenant_id)
        raise RuntimePrimitives::CircuitOpenError, "Circuit open for tenant #{tenant_id}" if @circuit_breaker.open?(tenant_id)
        return if @rate_limiter.allow?(tenant_id)

        raise RuntimePrimitives::RateLimitError, "Rate limit exceeded for tenant #{tenant_id}"
      end

      def with_backpressure
        acquire_slot!
        yield
      ensure
        release_slot
      end

      def acquire_slot!
        @inflight_mutex.synchronize do
          raise RuntimePrimitives::RateLimitError, "Adaptive backpressure engaged (max_inflight=#{@max_inflight})" if @inflight_count >= @max_inflight

          @inflight_count += 1
        end
      end

      def release_slot
        @inflight_mutex.synchronize { @inflight_count -= 1 if @inflight_count.positive? }
      end

      def validate_channel!(channel)
        norm = channel.to_s.strip.downcase
        return norm if ALLOWED_CHANNELS.include?(norm)

        raise RuntimePrimitives::ValidationError, "Unsupported channel '#{channel}'. Allowed: #{ALLOWED_CHANNELS.join(', ')}"
      end

      def build_payload(channel, body, sender, thread_id, metadata, ingestion, tenant_id, nonce)
        {
          'channel' => channel,
          'body' => body.to_s,
          'sender' => sender.to_s,
          'thread_id' => thread_id.to_s,
          'metadata' => metadata.is_a?(Hash) ? metadata : {},
          'checksum_sha256' => ingestion[:sha256],
          'byte_size' => ingestion[:bytes],
          'chunk_count' => ingestion[:chunks],
          'batch_size' => ingestion[:batch_size],
          'degraded_mode' => @degraded_registry.degraded?(tenant_id),
          'idempotency_nonce' => nonce,
          'ingested_at' => Time.now.utc.iso8601
        }
      end

      def persist_message(tenant_id, actor_id, payload, idempotency_key)
        @repo.create_state(
          tenant_id: tenant_id, feature_id: FEATURE_ID, entity_key: ENTITY_KEY,
          payload: payload, actor_id: actor_id, idempotency_key: idempotency_key
        )
      end

      def replayed_record?(record, nonce)
        stored = record[:payload]['idempotency_nonce'] || record[:payload][:idempotency_nonce]
        stored != nonce
      end

      def finalize_create(tenant_id, actor_id, record, replayed, ingestion, signing_secret)
        unless replayed
          @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id,
                             units: 1, operation: 'create_message')
          append_audit_if_signed(tenant_id, actor_id, 'create_message',
                                 { id: record[:id], sha256: ingestion[:sha256] }, signing_secret)
        end
        @circuit_breaker.record_success(tenant_id)
        event = build_event(tenant_id, record[:id], replayed ? 'replayed' : 'ingested', record)
        {
          record: record, event: event, replayed: replayed, ingestion: ingestion,
          usage_total: @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID),
          sla_p95_ms: SLA_P95_MS
        }
      end

      def merge_update_payload(current_payload, body, metadata, expected_sha256)
        merged = current_payload.dup
        unless body.nil?
          ingestion = ingest_chunked(body: body, expected_sha256: expected_sha256)
          merged['body'] = body.to_s
          merged['checksum_sha256'] = ingestion[:sha256]
          merged['byte_size'] = ingestion[:bytes]
          merged['chunk_count'] = ingestion[:chunks]
        end
        merged['metadata'] = metadata if metadata.is_a?(Hash)
        merged
      end

      def append_audit_if_signed(tenant_id, actor_id, action, payload, signing_secret)
        return if signing_secret.to_s.empty?

        @repo.append_audit(
          tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id,
          action: action, payload: payload, signing_secret: signing_secret
        )
      end

      def build_event(tenant_id, id, action, record)
        RuntimePrimitives.cloud_event(
          type: EVENT_TYPE, source: EVENT_SOURCE, subject: "message:#{id}:#{action}",
          tenant_id: tenant_id, data: { id: id, version: record[:version], status: record[:status],
                                        channel: record[:payload]['channel'],
                                        checksum_sha256: record[:payload]['checksum_sha256'],
                                        degraded_mode: record[:payload]['degraded_mode'] }
        )
      end
    end
  end
end
