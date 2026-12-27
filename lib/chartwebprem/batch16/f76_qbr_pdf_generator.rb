# frozen_string_literal: true

require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch16
    # R21-F76: R01 Executive Support SLA & QBR PDF Report Generator
    # Generates account-scoped QBR PDF metadata with deterministic SHA-256 digests and CSV fallback in degraded mode.
    class F76QbrPdfGenerator
      FEATURE_ID = 'R21-F76'
      ENTITY_KEY = 'chartwebprem_qbr_reports_f76'
      EVENT_TYPE = 'com.meridian.r21.r01_executive_support_sla_qbr_pdf_report_generator.v1'
      CONTRACT_VERSION = 'internal.core.v1'
      QUARTER_PATTERN = /\A20\d{2}-Q[1-4]\z/

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_report(tenant_id:, actor_id:, account_name:, quarter:,
                        sla_attainment_pct:, csat_score:, idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_report_payload(
            tenant_id: tenant_id,
            account_name: account_name,
            quarter: quarter,
            sla_attainment_pct: sla_attainment_pct,
            csat_score: csat_score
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
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          actor_id: actor_id,
          units: 1,
          operation: 'create_report'
        )
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_report(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "QBR report #{id} not found" unless record

        record
      end

      def list_reports(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_report(tenant_id:, actor_id:, id:, expected_version:, account_name: nil,
                        quarter: nil, sla_attainment_pct: nil, csat_score: nil)
        guard_tenant!(tenant_id)
        existing = get_report(tenant_id: tenant_id, id: id)
        current = existing[:payload]
        updated_payload = build_report_payload(
          tenant_id: tenant_id,
          account_name: account_name.nil? ? current['account_name'] : account_name,
          quarter: quarter.nil? ? current['quarter'] : quarter,
          sla_attainment_pct: sla_attainment_pct.nil? ? current['sla_attainment_pct'] : sla_attainment_pct,
          csat_score: csat_score.nil? ? current['csat_score'] : csat_score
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
        @repo.record_usage(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          actor_id: actor_id,
          units: 1,
          operation: 'update_report'
        )
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_report(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "QBR report #{id} not found" unless deleted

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

      def build_report_payload(tenant_id:, account_name:, quarter:, sla_attainment_pct:, csat_score:)
        normalized_account = account_name.to_s.strip
        raise ArgumentError, 'account_name is required' if normalized_account.empty?

        normalized_quarter = quarter.to_s.strip
        raise ArgumentError, 'quarter must match YYYY-Q[1-4]' unless QUARTER_PATTERN.match?(normalized_quarter)

        validate_numeric_range!(sla_attainment_pct, 0.0..100.0, 'sla_attainment_pct')
        validate_numeric_range!(csat_score, 0.0..5.0, 'csat_score')

        digest_input = "#{tenant_id}:#{normalized_account}:#{normalized_quarter}:#{sla_attainment_pct}:#{csat_score}"
        pdf_sha256 = Digest::SHA256.hexdigest(digest_input)
        degraded = @degraded_registry.degraded?(tenant_id)
        render_mode = degraded ? 'csv_metrics_fallback' : 'r01_branded_qbr_pdf'

        {
          'contract_version' => CONTRACT_VERSION,
          'account_name' => normalized_account,
          'quarter' => normalized_quarter,
          'sla_attainment_pct' => sla_attainment_pct,
          'csat_score' => csat_score,
          'pdf_sha256' => pdf_sha256,
          'account_scoped' => true,
          'render_mode' => render_mode,
          'degraded_mode' => degraded
        }
      end

      def validate_numeric_range!(value, range, field_name)
        raise ArgumentError, "#{field_name} must be a Numeric in #{range}" unless value.is_a?(Numeric) && range.cover?(value)
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/qbr-pdf-generator',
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
