# frozen_string_literal: true

require 'json'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch6
    # R21-F30: R34 Neural OCR & R43 Attachment Ingestion
    # Confidence-routed OCR engine selection, normalized word bounding box validation,
    # deterministic Markdown table serialization, and SHA-256 extraction digests.
    class F30NeuralOcr
      FEATURE_ID = 'R21-F30'
      ENTITY_KEY = 'chartwebprem_ocr_extraction_jobs_f30'
      EVENT_TYPE = 'com.meridian.r21.r34_neural_ocr_r43_attachment_ingestion.v1'
      CONTRACT_VERSION = 'contracts.pdf.ops.http.v1'

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def select_engine(confidence:, degraded: false)
        conf = validate_confidence!(confidence)
        return 'tesseract_fast' if degraded || conf >= 0.90
        return 'surya_layout' if conf >= 0.70

        'minicpm_v_vision'
      end

      def rows_to_markdown(rows)
        return '' if rows.nil? || rows.empty?

        normalized = Array(rows).map do |row|
          raise ArgumentError, 'Each table row must be an Array' unless row.is_a?(Array)

          row.map { |cell| cell.to_s.gsub(/\r?\n/, ' ').gsub('|', '\\|').strip }
        end
        width = normalized.map(&:length).max
        raise ArgumentError, 'Table rows must contain at least one column' if width.nil? || width.zero?

        padded = normalized.map { |row| row + Array.new(width - row.length, '') }
        header = "| #{padded.first.join(' | ')} |"
        separator = "| #{Array.new(width, '---').join(' | ')} |"
        body = padded.drop(1).map { |row| "| #{row.join(' | ')} |" }
        ([header, separator] + body).join("\n")
      end

      def create_job(tenant_id:, actor_id:, attachment_name:, confidence:, rows: [], boxes: [], idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_job_payload(
            tenant_id: tenant_id,
            attachment_name: attachment_name,
            confidence: confidence,
            rows: rows,
            boxes: boxes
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_job')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_job(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "OCR job #{id} not found" unless record

        record
      end

      def list_jobs(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_job(tenant_id:, actor_id:, id:, expected_version:, confidence:, rows: nil, boxes: nil)
        guard_tenant!(tenant_id)
        existing = get_job(tenant_id: tenant_id, id: id)
        existing_payload = existing[:payload]
        effective_rows = rows.nil? ? (existing_payload['rows'] || []) : rows
        effective_boxes = boxes.nil? ? (existing_payload['boxes'] || []) : boxes

        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_job_payload(
            tenant_id: tenant_id,
            attachment_name: existing_payload['attachment_name'],
            confidence: confidence,
            rows: effective_rows,
            boxes: effective_boxes
          )
        end

        updated = @repo.update_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          id: id,
          expected_version: expected_version,
          payload: payload
        )
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_job')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_job(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "OCR job #{id} not found" unless deleted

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

      def validate_confidence!(confidence)
        val = Float(confidence)
        raise ArgumentError, 'confidence must be between 0.0 and 1.0' unless val.finite? && val.between?(0.0, 1.0)

        val
      rescue TypeError
        raise ArgumentError, 'confidence must be a number between 0.0 and 1.0'
      end

      def validate_boxes!(boxes)
        Array(boxes).map do |box|
          raise ArgumentError, 'Each bounding box entry must be a Hash' unless box.is_a?(Hash)

          text = (box['text'] || box[:text]).to_s
          coords = box['bbox'] || box[:bbox]
          raise ArgumentError, 'bbox must be an Array of 4 normalized floats [x0, y0, x1, y1]' unless coords.is_a?(Array) && coords.length == 4

          x0, y0, x1, y1 = coords.map { |c| Float(c) }
          valid_range = [x0, y0, x1, y1].all? { |c| c.finite? && c.between?(0.0, 1.0) }
          raise ArgumentError, 'bbox coordinates must be within [0.0, 1.0]' unless valid_range
          raise ArgumentError, 'bbox must satisfy x0 <= x1 and y0 <= y1' unless x0 <= x1 && y0 <= y1

          { 'text' => text, 'bbox' => [x0.round(6), y0.round(6), x1.round(6), y1.round(6)] }
        end
      rescue TypeError
        raise ArgumentError, 'bbox coordinates must be numeric'
      end

      def build_job_payload(tenant_id:, attachment_name:, confidence:, rows:, boxes:)
        clean_name = attachment_name.to_s.strip
        raise ArgumentError, 'attachment_name is required' if clean_name.empty?

        conf = validate_confidence!(confidence)
        degraded = @degraded_registry.degraded?(tenant_id)
        engine = select_engine(confidence: conf, degraded: degraded)
        normalized_boxes = validate_boxes!(boxes)
        markdown_table = rows_to_markdown(rows)
        canonical_rows = Array(rows).map { |r| Array(r).map(&:to_s) }

        digest_input = {
          'contract_version' => CONTRACT_VERSION,
          'attachment_name' => clean_name,
          'confidence' => conf.round(4),
          'engine' => engine,
          'boxes' => normalized_boxes,
          'markdown_table' => markdown_table
        }
        extraction_sha256 = Chartwebprem::RuntimePrimitives.sha256_hex(JSON.generate(digest_input))

        {
          'contract_version' => CONTRACT_VERSION,
          'attachment_name' => clean_name,
          'confidence' => conf.round(4),
          'engine' => engine,
          'degraded_mode' => degraded,
          'boxes' => normalized_boxes,
          'rows' => canonical_rows,
          'markdown_table' => markdown_table,
          'extraction_sha256' => extraction_sha256
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/neural-ocr',
          subject: record[:id],
          tenant_id: record[:tenant_id],
          data: {
            action: action,
            version: record[:version],
            entity_key: ENTITY_KEY,
            contract_version: CONTRACT_VERSION,
            engine: record[:payload]['engine'],
            extraction_sha256: record[:payload]['extraction_sha256']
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
