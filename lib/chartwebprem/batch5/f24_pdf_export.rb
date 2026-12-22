# frozen_string_literal: true

require 'cgi'
require 'json'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch5
    # R21-F24: R01 Deterministic PDF & Branded Report Export
    # XSS-safe deterministic AST-to-HTML serializer with canonical SHA-256 fingerprint,
    # per-tenant degraded-mode HTML fallback, optimistic locking, and immutable usage ledger.
    class F24PdfExport
      FEATURE_ID = 'R21-F24'
      ENTITY_KEY = 'chartwebprem_document_export_jobs_f24'
      EVENT_TYPE = 'com.meridian.r21.r01_deterministic_pdf_branded_report_export.v1'
      CONTRACT_VERSION = 'contracts.pdf.render.http.v1'
      ALLOWED_FORMATS = %w[pdf_a4 pdf_letter html_fallback].freeze
      BRAND_HEX_PATTERN = /\A#[0-9a-fA-F]{6}\z/

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def render_deterministic_html(title:, brand_hex:, sections:)
        clean_title = title.to_s.strip
        raise ArgumentError, 'title is required' if clean_title.empty?

        clean_brand = validate_brand_hex!(brand_hex)
        normalized_sections = normalize_sections(sections)

        rendered_sections = normalized_sections.map do |section|
          heading = CGI.escapeHTML(section['heading'])
          body = CGI.escapeHTML(section['body'])
          %(<section><h2>#{heading}</h2><p>#{body}</p></section>)
        end.join

        escaped_title = CGI.escapeHTML(clean_title)
        html = [
          %(<!DOCTYPE html><html><head><meta charset="utf-8"><title>#{escaped_title}</title>),
          %[<style>:root{--brand:#{clean_brand};}h1,h2{color:var(--brand);}</style></head>],
          %(<body><main data-contract="#{CONTRACT_VERSION}"><h1>#{escaped_title}</h1>#{rendered_sections}</main></body></html>)
        ].join
        {
          html: html,
          render_sha256: Chartwebprem::RuntimePrimitives.sha256_hex(html)
        }
      end

      def create_export_job(tenant_id:, actor_id:, title:, brand_hex:, sections:, format: 'pdf_a4', idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_export_payload(
            tenant_id: tenant_id,
            title: title,
            brand_hex: brand_hex,
            sections: sections,
            format: format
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_export_job')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_export_job(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Export job #{id} not found" unless record

        record
      end

      def list_export_jobs(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_export_job(tenant_id:, actor_id:, id:, expected_version:, title: nil, brand_hex: nil,
                            sections: nil, format: nil, status: 'active')
        guard_tenant!(tenant_id)
        existing = get_export_job(tenant_id: tenant_id, id: id)
        old = existing[:payload]
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_export_payload(
            tenant_id: tenant_id,
            title: title.nil? ? old['title'] : title,
            brand_hex: brand_hex.nil? ? old['brand_hex'] : brand_hex,
            sections: sections.nil? ? old['sections'] : sections,
            format: format.nil? ? old['requested_format'] : format
          )
        end

        updated = @repo.update_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          id: id,
          expected_version: expected_version,
          payload: payload,
          status: status
        )
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_export_job')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_export_job(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Export job #{id} not found" unless deleted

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

      def build_export_payload(tenant_id:, title:, brand_hex:, sections:, format:)
        requested_format = validate_format!(format)
        clean_brand = validate_brand_hex!(brand_hex)
        normalized_sections = normalize_sections(sections)
        rendered = render_deterministic_html(title: title, brand_hex: clean_brand, sections: normalized_sections)
        degraded = @degraded_registry.degraded?(tenant_id)
        effective_format = degraded ? 'html_fallback' : requested_format

        {
          'title' => title.to_s.strip,
          'brand_hex' => clean_brand,
          'sections' => normalized_sections,
          'requested_format' => requested_format,
          'effective_format' => effective_format,
          'degraded_mode' => degraded,
          'contract_version' => CONTRACT_VERSION,
          'rendered_html' => rendered[:html],
          'render_sha256' => rendered[:render_sha256]
        }
      end

      def validate_brand_hex!(brand_hex)
        value = brand_hex.to_s.strip
        raise ArgumentError, "Invalid brand_hex: #{value}" unless BRAND_HEX_PATTERN.match?(value)

        value.downcase
      end

      def validate_format!(format)
        value = format.to_s.strip
        raise ArgumentError, "Unsupported format: #{value}" unless ALLOWED_FORMATS.include?(value)

        value
      end

      def normalize_sections(sections)
        list = Array(sections)
        raise ArgumentError, 'at least one section is required' if list.empty?

        list.map do |section|
          raise ArgumentError, 'each section must be a Hash' unless section.is_a?(Hash)

          heading = (section[:heading] || section['heading']).to_s.strip
          body = (section[:body] || section['body']).to_s
          raise ArgumentError, 'section heading is required' if heading.empty?

          { 'heading' => heading, 'body' => body }
        end
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/pdf-export',
          subject: record[:id],
          tenant_id: record[:tenant_id],
          data: {
            action: action,
            version: record[:version],
            entity_key: ENTITY_KEY,
            effective_format: record[:payload]['effective_format'],
            render_sha256: record[:payload]['render_sha256']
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
