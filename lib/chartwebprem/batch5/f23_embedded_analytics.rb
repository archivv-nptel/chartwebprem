# frozen_string_literal: true

require 'base64'
require 'json'
require 'openssl'
require 'securerandom'
require 'time'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch5
    # R21-F23: R37 Embedded Analytics & Executive Dashboards
    # Report schedule CRUD with optimistic locking, idempotency, immutable usage ledger,
    # CloudEvents 1.0 emission, degraded-mode static KPI fallback, and short-lived HS256
    # RFC 7519 embed JWT minting/verification bound to tenant_id.
    class F23EmbeddedAnalytics
      FEATURE_ID = 'R21-F23'
      ENTITY_KEY = 'chartwebprem_report_schedules_f23'
      EVENT_TYPE = 'com.meridian.r21.r37_embedded_analytics_executive_dashboards.v1'
      CONTRACT_VERSION = 'contracts.bi.embed.jwt.v1'
      MAX_TTL_SECONDS = 900
      ALLOWED_CADENCES = %w[hourly daily weekly monthly].freeze

      def initialize(repo:, signing_secret_provider: nil, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @signing_secret_provider = signing_secret_provider || -> { ENV['CHARTWEBPREM_SIGNING_SECRET'].to_s }
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_schedule(tenant_id:, actor_id:, name:, dashboard_id:, cadence:, recipients: [], filters: {}, idempotency_key: nil)
        guard_tenant!(tenant_id)
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_schedule_payload(
            tenant_id: tenant_id,
            name: name,
            dashboard_id: dashboard_id,
            cadence: cadence,
            recipients: recipients,
            filters: filters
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_schedule')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_schedule(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Report schedule #{id} not found" unless record

        record
      end

      def list_schedules(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_schedule(tenant_id:, actor_id:, id:, expected_version:, cadence: nil, recipients: nil, filters: nil, status: 'active')
        guard_tenant!(tenant_id)
        existing = get_schedule(tenant_id: tenant_id, id: id)
        old = existing[:payload]
        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          degraded = @degraded_registry.degraded?(tenant_id)
          next_cadence = cadence ? validate_cadence!(cadence) : old['cadence']
          next_recipients = recipients.nil? ? old['recipients'] : normalize_recipients(recipients)
          next_filters = filters.nil? ? old['filters'] : normalize_filters(filters)
          updated_body = old.merge(
            'cadence' => next_cadence,
            'recipients' => next_recipients,
            'filters' => next_filters,
            'degraded_mode' => degraded,
            'static_kpi_fallback' => degraded
          )
          updated_body['contract_sha256'] = Chartwebprem::RuntimePrimitives.sha256_hex(
            JSON.generate(updated_body.reject { |k, _| k == 'contract_sha256' })
          )
          updated_body
        end

        updated = @repo.update_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          id: id,
          expected_version: expected_version,
          payload: payload,
          status: status
        )
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_schedule')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def delete_schedule(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Report schedule #{id} not found" unless deleted

        { deleted: true, id: id.to_s, feature_id: FEATURE_ID }
      end

      def mint_embed_token(tenant_id:, actor_id:, id:, ttl_seconds: 300)
        guard_tenant!(tenant_id)
        secret = signing_secret!
        ttl = validate_ttl!(ttl_seconds)
        schedule = get_schedule(tenant_id: tenant_id, id: id)

        result, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          now = Time.now.utc.to_i
          exp = now + ttl
          degraded = @degraded_registry.degraded?(tenant_id)
          header = { 'alg' => 'HS256', 'typ' => 'JWT', 'cwp_contract' => CONTRACT_VERSION }
          claims = {
            'iss' => 'chartwebprem',
            'sub' => actor_id.to_s,
            'jti' => SecureRandom.uuid,
            'tenant_id' => tenant_id.to_s,
            'schedule_id' => schedule[:id],
            'dashboard_id' => schedule[:payload]['dashboard_id'],
            'contract_version' => CONTRACT_VERSION,
            'degraded_mode' => degraded,
            'static_kpi_fallback' => degraded,
            'iat' => now,
            'exp' => exp
          }
          signing_input = "#{base64url_encode(JSON.generate(header))}.#{base64url_encode(JSON.generate(claims))}"
          sig = OpenSSL::HMAC.digest('SHA256', secret, signing_input)
          token = "#{signing_input}.#{base64url_encode(sig)}"
          { token: token, claims: claims, exp: exp, degraded: degraded }
        end

        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'mint_embed_token')
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/embedded-analytics/tokens',
          subject: schedule[:id],
          tenant_id: tenant_id,
          data: { action: 'embed_token_minted', contract_version: CONTRACT_VERSION, ttl_seconds: ttl, entity_key: ENTITY_KEY }
        )
        {
          feature_id: FEATURE_ID,
          contract_version: CONTRACT_VERSION,
          token: result[:token],
          expires_at: Time.at(result[:exp]).utc.iso8601,
          ttl_seconds: ttl,
          degraded_mode: result[:degraded],
          static_kpi_fallback: result[:degraded],
          event: event,
          latency_ms: latency_ms
        }
      end

      def verify_embed_token(token:, expected_tenant_id:)
        secret = signing_secret!
        parts = token.to_s.split('.')
        raise Chartwebprem::RuntimePrimitives::ValidationError, 'Malformed JWT format' unless parts.length == 3

        signing_input = "#{parts[0]}.#{parts[1]}"
        expected_sig = base64url_encode(OpenSSL::HMAC.digest('SHA256', secret, signing_input))
        unless Chartwebprem::AuthGuard.secure_compare(expected_sig, parts[2])
          raise Chartwebprem::RuntimePrimitives::ForbiddenError, 'Invalid JWT signature'
        end

        header, claims = decode_jwt_segments(parts[0], parts[1])
        raise Chartwebprem::RuntimePrimitives::ForbiddenError, 'Unsupported JWT algorithm' unless header['alg'] == 'HS256'

        if claims['exp'].to_i <= Time.now.utc.to_i
          raise Chartwebprem::RuntimePrimitives::ForbiddenError, 'Embed JWT has expired'
        end

        unless Chartwebprem::AuthGuard.secure_compare(claims['tenant_id'].to_s, expected_tenant_id.to_s)
          raise Chartwebprem::RuntimePrimitives::ForbiddenError, 'Embed JWT tenant mismatch'
        end

        { valid: true, claims: claims }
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
        raise ArgumentError, 'Signing secret must be at least 32 bytes' if secret.bytesize < 32

        secret
      end

      def build_schedule_payload(tenant_id:, name:, dashboard_id:, cadence:, recipients:, filters:)
        clean_name = name.to_s.strip
        clean_dashboard_id = dashboard_id.to_s.strip
        raise Chartwebprem::RuntimePrimitives::ValidationError, 'name is required' if clean_name.empty?
        raise Chartwebprem::RuntimePrimitives::ValidationError, 'dashboard_id is required' if clean_dashboard_id.empty?

        degraded = @degraded_registry.degraded?(tenant_id)
        body = {
          'name' => clean_name,
          'dashboard_id' => clean_dashboard_id,
          'cadence' => validate_cadence!(cadence),
          'recipients' => normalize_recipients(recipients),
          'filters' => normalize_filters(filters),
          'contract_version' => CONTRACT_VERSION,
          'degraded_mode' => degraded,
          'static_kpi_fallback' => degraded
        }
        body['contract_sha256'] = Chartwebprem::RuntimePrimitives.sha256_hex(JSON.generate(body))
        body
      end

      def validate_cadence!(cadence)
        value = cadence.to_s.strip.downcase
        return value if ALLOWED_CADENCES.include?(value)

        raise Chartwebprem::RuntimePrimitives::ValidationError,
              "Invalid cadence '#{cadence}'; allowed: #{ALLOWED_CADENCES.join(', ')}"
      end

      def validate_ttl!(ttl_seconds)
        ttl = Integer(ttl_seconds)
        return ttl if (1..MAX_TTL_SECONDS).include?(ttl)

        raise Chartwebprem::RuntimePrimitives::ValidationError, "ttl_seconds must be between 1 and #{MAX_TTL_SECONDS}"
      rescue ArgumentError, TypeError
        raise Chartwebprem::RuntimePrimitives::ValidationError, "ttl_seconds must be an integer between 1 and #{MAX_TTL_SECONDS}"
      end

      def normalize_recipients(recipients)
        Array(recipients).map { |r| r.to_s.strip }.reject(&:empty?).uniq
      end

      def normalize_filters(filters)
        filters.is_a?(Hash) ? filters.transform_keys(&:to_s) : {}
      end

      def base64url_encode(data)
        Base64.urlsafe_encode64(data, padding: false)
      end

      def base64url_decode(segment)
        padded = segment + ('=' * ((4 - (segment.length % 4)) % 4))
        Base64.urlsafe_decode64(padded)
      end

      def decode_jwt_segments(header_b64, payload_b64)
        header = JSON.parse(base64url_decode(header_b64))
        claims = JSON.parse(base64url_decode(payload_b64))
        [header, claims]
      rescue JSON::ParserError, ArgumentError
        raise Chartwebprem::RuntimePrimitives::ValidationError, 'Malformed JWT payload'
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/embedded-analytics',
          subject: record[:id],
          tenant_id: record[:tenant_id],
          data: { action: action, version: record[:version], entity_key: ENTITY_KEY, contract_version: CONTRACT_VERSION }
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
