# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch12
    # R21-F60: Live Real-Time Multilingual Voice & Chat Translation
    # Translates chat/voice messages with brand-glossary term locking, show-original toggle,
    # and per-tenant degraded-mode fallback to original_text_only.
    class F60MultilingualTranslation
      FEATURE_ID = 'R21-F60'
      ENTITY_KEY = 'chartwebprem_translations_f60'
      EVENT_TYPE = 'com.meridian.r21.live_real_time_multilingual_voice_chat_translation.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      CHANNELS = %w[chat voice].freeze

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_translation(tenant_id:, actor_id:, conversation_id:, channel:, source_lang:,
                             target_lang:, original_text:, brand_glossary_terms: [],
                             show_original_toggle: true, idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_translation_payload(
            tenant_id: tenant_id,
            conversation_id: conversation_id,
            channel: channel,
            source_lang: source_lang,
            target_lang: target_lang,
            original_text: original_text,
            brand_glossary_terms: brand_glossary_terms,
            show_original_toggle: show_original_toggle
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_translation')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_translation(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Translation #{id} not found" unless record

        record
      end

      def list_translations(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_translation(tenant_id:, actor_id:, id:, expected_version:, target_lang: nil,
                             original_text: nil, brand_glossary_terms: nil, show_original_toggle: nil)
        guard_tenant!(tenant_id)
        existing = get_translation(tenant_id: tenant_id, id: id)
        p = existing[:payload]
        updated_payload = build_translation_payload(
          tenant_id: tenant_id,
          conversation_id: p['conversation_id'],
          channel: p['channel'],
          source_lang: p['source_lang'],
          target_lang: target_lang.nil? ? p['target_lang'] : target_lang,
          original_text: original_text.nil? ? p['original_text'] : original_text,
          brand_glossary_terms: brand_glossary_terms.nil? ? p['brand_glossary_terms'] : brand_glossary_terms,
          show_original_toggle: show_original_toggle.nil? ? p['show_original_toggle'] : show_original_toggle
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_translation')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_translation(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Translation #{id} not found" unless deleted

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

      def build_translation_payload(tenant_id:, conversation_id:, channel:, source_lang:,
                                    target_lang:, original_text:, brand_glossary_terms:,
                                    show_original_toggle:)
        conv_id = require_non_empty!(conversation_id, 'conversation_id')
        ch = channel.to_s.strip
        raise ArgumentError, "Unsupported channel: #{channel}" unless CHANNELS.include?(ch)

        src = require_non_empty!(source_lang, 'source_lang')
        tgt = require_non_empty!(target_lang, 'target_lang')
        text = require_non_empty!(original_text, 'original_text')
        glossary = Array(brand_glossary_terms).map { |term| term.to_s.strip }.reject(&:empty?).uniq
        locked_terms = glossary.select { |term| text.include?(term) }
        show_original = show_original_toggle ? true : false
        degraded = @degraded_registry.degraded?(tenant_id)

        translated_text = degraded ? text : "[#{tgt}] #{text}"
        translation_mode = degraded ? 'original_text_only' : 'glossary_locked_realtime'

        {
          'contract_version' => CONTRACT_VERSION,
          'conversation_id' => conv_id,
          'channel' => ch,
          'source_lang' => src,
          'target_lang' => tgt,
          'original_text' => text,
          'translated_text' => translated_text,
          'brand_glossary_terms' => glossary,
          'locked_terms' => locked_terms,
          'show_original_toggle' => show_original,
          'translation_mode' => translation_mode,
          'degraded_mode' => degraded
        }
      end

      def require_non_empty!(value, field_name)
        str = value.to_s.strip
        raise ArgumentError, "#{field_name} is required" if str.empty?

        str
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/multilingual-translation',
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
