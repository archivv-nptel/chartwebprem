# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch6
    # R21-F29: R02 Multilingual TTS & R10 Voice Command Mode
    # VAD speech-frame endpointing segmenter, deterministic multilingual sentence chunking
    # for streaming TTS, tenant-isolated degraded-mode text fallback, optimistic locking,
    # idempotency, immutable usage ledger, and CloudEvents 1.0 envelopes.
    class F29VoiceTts
      FEATURE_ID = 'R21-F29'
      ENTITY_KEY = 'chartwebprem_audio_media_sessions_f29'
      EVENT_TYPE = 'com.meridian.r21.r02_multilingual_tts_r10_voice_command_mode.v1'
      CONTRACT_VERSION = 'contracts.audio.tts.http.v1'
      ALLOWED_CODECS = %w[opus pcm16 text_fallback].freeze
      SUPPORTED_LOCALES = %w[en-US es-ES fr-FR de-DE ja-JP hi-IN].freeze
      SENTENCE_SPLIT_REGEX = /(?<=[.!?।。！？])\s*/u

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_session(tenant_id:, actor_id:, locale:, codec:, text:, energy_frames: [], vad_threshold: 0.35, idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_session_payload(
            tenant_id: tenant_id,
            locale: locale,
            codec: codec,
            text: text,
            energy_frames: energy_frames,
            vad_threshold: vad_threshold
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_session')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_session(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Session #{id} not found" unless record

        record
      end

      def list_sessions(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_session(tenant_id:, actor_id:, id:, expected_version:, locale: nil, codec: nil, text: nil, energy_frames: nil, vad_threshold: 0.35)
        guard_tenant!(tenant_id)
        existing = get_session(tenant_id: tenant_id, id: id)
        existing_payload = existing[:payload]

        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_session_payload(
            tenant_id: tenant_id,
            locale: locale || existing_payload['locale'],
            codec: codec || existing_payload['requested_codec'],
            text: text || existing_payload['text'],
            energy_frames: energy_frames.nil? ? existing_payload['energy_frames'] : energy_frames,
            vad_threshold: vad_threshold
          )
        end

        updated = @repo.update_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          id: id,
          expected_version: expected_version,
          payload: payload
        )
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_session')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_session(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Session #{id} not found" unless deleted

        { deleted: true, id: id.to_s, feature_id: FEATURE_ID }
      end

      # Energy-threshold VAD endpointing returning contiguous speech segments as [start_idx, end_idx].
      def segment_vad_frames(energy_frames:, threshold: 0.35)
        thresh = threshold.to_f
        raise ArgumentError, 'threshold must be between 0.0 and 1.0' unless thresh.between?(0.0, 1.0)

        frames = Array(energy_frames).map(&:to_f)
        segments = []
        seg_start = nil

        frames.each_with_index do |energy, idx|
          if energy >= thresh
            seg_start = idx if seg_start.nil?
          elsif !seg_start.nil?
            segments << [seg_start, idx - 1]
            seg_start = nil
          end
        end

        segments << [seg_start, frames.length - 1] unless seg_start.nil?
        segments
      end

      # Deterministic sentence-chunking plan for streaming multilingual TTS playback.
      def chunk_text(text)
        clean = text.to_s.strip
        raise ArgumentError, 'text must be non-empty' if clean.empty?

        clean.split(SENTENCE_SPLIT_REGEX).map(&:strip).reject(&:empty?)
      end

      def total_usage(tenant_id:)
        @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
      end

      private

      def guard_tenant!(tenant_id)
        raise Chartwebprem::RuntimePrimitives::RateLimitError, 'Rate limit exceeded' unless @rate_limiter.allow?(tenant_id)
        raise Chartwebprem::RuntimePrimitives::CircuitOpenError, 'Circuit breaker open' if @circuit_breaker.open?(tenant_id)
      end

      def build_session_payload(tenant_id:, locale:, codec:, text:, energy_frames:, vad_threshold:)
        clean_locale = locale.to_s.strip
        raise ArgumentError, "Unsupported locale: #{clean_locale}" unless SUPPORTED_LOCALES.include?(clean_locale)

        clean_codec = codec.to_s.strip
        raise ArgumentError, "Unsupported codec: #{clean_codec}" unless ALLOWED_CODECS.include?(clean_codec)

        chunks = chunk_text(text)
        frames = Array(energy_frames).map(&:to_f)
        segments = segment_vad_frames(energy_frames: frames, threshold: vad_threshold)
        degraded = @degraded_registry.degraded?(tenant_id)
        effective_codec = degraded ? 'text_fallback' : clean_codec

        {
          'contract_version' => CONTRACT_VERSION,
          'locale' => clean_locale,
          'requested_codec' => clean_codec,
          'effective_codec' => effective_codec,
          'degraded_mode' => degraded,
          'text' => text.to_s.strip,
          'tts_chunks' => chunks,
          'chunk_count' => chunks.length,
          'energy_frames' => frames,
          'vad_threshold' => vad_threshold.to_f,
          'vad_segments' => segments,
          'content_digest_sha256' => Chartwebprem::RuntimePrimitives.sha256_hex("#{clean_locale}:#{effective_codec}:#{chunks.join('|')}")
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/voice-tts',
          subject: record[:id],
          tenant_id: record[:tenant_id],
          data: {
            action: action,
            version: record[:version],
            entity_key: ENTITY_KEY,
            contract_version: CONTRACT_VERSION,
            effective_codec: record[:payload]['effective_codec'],
            degraded_mode: record[:payload]['degraded_mode']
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
