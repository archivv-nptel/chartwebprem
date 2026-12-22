# frozen_string_literal: true

require 'base64'
require 'json'
require 'openssl'
require 'securerandom'
require 'time'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'
require_relative '../auth_guard'

module Chartwebprem
  module Batch3
    # R21-F12: Typed MCP Server & Tool-Schema Contract.
    # Provides strict JSON-Schema parameter validation, R22 HMAC-SHA256 capability token
    # issuance/verification, HITL approval state machine, tenant-isolated degraded-mode
    # read-only fallback for mutating tools, Idempotency-Key replay, optimistic locking,
    # immutable usage ledger accounting, and CloudEvents 1.0 envelopes.
    class F12McpGateway
      FEATURE_ID = 'R21-F12'
      ENTITY_KEY = 'chartwebprem_mcp_tool_invocations_f12'
      EVENT_TYPE = 'com.meridian.r21.typed_mcp_server_tool_schema_contract.v1'
      CONTRACT_VERSION = 'contracts.mcp.gateway.v1'
      MIN_SECRET_BYTES = 32
      DEFAULT_TOKEN_TTL_SECONDS = 300
      TOKEN_PREFIX = 'mcp_cap_'
      SOURCE_URI = '/api/v2/chartwebprem/mcp-gateway'
      SUPPORTED_TYPES = %w[string integer number boolean array object].freeze

      def initialize(repo:, signing_secret_provider: nil, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @signing_secret_provider = signing_secret_provider || -> { ENV['CHARTWEBPREM_SIGNING_SECRET'].to_s }
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def validate_schema!(schema:, arguments:)
        raise Chartwebprem::RuntimePrimitives::ValidationError, 'Schema must be an object' unless schema.is_a?(Hash)
        raise Chartwebprem::RuntimePrimitives::ValidationError, 'Arguments must be an object' unless arguments.is_a?(Hash)

        norm_schema = stringify_deep(schema)
        norm_args = stringify_deep(arguments)
        properties = norm_schema.fetch('properties', {})
        raise Chartwebprem::RuntimePrimitives::ValidationError, 'Schema properties must be an object' unless properties.is_a?(Hash)

        validate_required_fields!(norm_schema, norm_args)
        validate_additional_properties!(norm_schema, properties, norm_args)
        validate_property_values!(properties, norm_args)
        true
      end

      def issue_capability_token(tenant_id:, actor_id:, tool_name:, scope: 'invoke',
                                 expires_in: DEFAULT_TOKEN_TTL_SECONDS, now: Time.now.utc)
        secret = signing_secret!
        clean_tenant = tenant_id.to_s.strip
        clean_actor = actor_id.to_s.strip
        clean_tool = tool_name.to_s.strip
        raise Chartwebprem::RuntimePrimitives::ValidationError,
              'tenant_id, actor_id, and tool_name are required' if clean_tenant.empty? || clean_actor.empty? || clean_tool.empty?

        payload = {
          'tenant_id' => clean_tenant,
          'actor_id' => clean_actor,
          'tool_name' => clean_tool,
          'scope' => scope.to_s,
          'contract_version' => CONTRACT_VERSION,
          'jti' => SecureRandom.uuid,
          'iat' => now.to_i,
          'exp' => now.to_i + expires_in.to_i
        }
        encoded = Base64.urlsafe_encode64(JSON.generate(payload), padding: false)
        signature = OpenSSL::HMAC.hexdigest('SHA256', secret, encoded)
        "#{TOKEN_PREFIX}#{encoded}.#{signature}"
      end

      def verify_capability_token!(token:, tenant_id:, tool_name:, now: Time.now.utc)
        secret = signing_secret!
        raw = token.to_s
        raise Chartwebprem::RuntimePrimitives::ForbiddenError, 'Capability token is required' unless raw.start_with?(TOKEN_PREFIX)

        encoded, sig = raw.delete_prefix(TOKEN_PREFIX).split('.', 2)
        raise Chartwebprem::RuntimePrimitives::ForbiddenError, 'Malformed capability token' if encoded.to_s.empty? || sig.to_s.empty?

        expected_sig = OpenSSL::HMAC.hexdigest('SHA256', secret, encoded)
        unless Chartwebprem::AuthGuard.secure_compare(sig, expected_sig)
          raise Chartwebprem::RuntimePrimitives::ForbiddenError, 'Invalid capability token signature'
        end

        payload = JSON.parse(Base64.urlsafe_decode64(encoded))
        validate_token_claims!(payload, tenant_id, tool_name, now)
        payload
      rescue JSON::ParserError, ArgumentError
        raise Chartwebprem::RuntimePrimitives::ForbiddenError, 'Corrupt capability token payload'
      end

      def create_tool_invocation(tenant_id:, actor_id:, tool_name:, schema:, arguments:, capability_token: nil,
                                 mutating: false, requires_approval: false, idempotency_key: nil)
        guard_tenant!(tenant_id)
        clean_tool = tool_name.to_s.strip
        raise Chartwebprem::RuntimePrimitives::ValidationError, 'tool_name is required' if clean_tool.empty?

        token_claims = verify_capability_token!(token: capability_token, tenant_id: tenant_id, tool_name: clean_tool)
        result, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          validate_schema!(schema: schema, arguments: arguments)
          build_invocation_payload(
            tenant_id: tenant_id,
            actor_id: actor_id,
            tool_name: clean_tool,
            schema: schema,
            arguments: arguments,
            token_claims: token_claims,
            mutating: mutating,
            requires_approval: requires_approval
          )
        end

        return build_degraded_fallback(tenant_id: tenant_id, tool_name: clean_tool, latency_ms: latency_ms) if result[:blocked]

        record = @repo.create_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          entity_key: ENTITY_KEY,
          payload: result[:payload],
          actor_id: actor_id,
          idempotency_key: idempotency_key
        )
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'invoke')
        build_envelope(record: record, latency_ms: latency_ms, action: result[:payload]['state'])
      end

      def get_invocation(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "MCP invocation #{id} not found" unless record

        record
      end

      def list_invocations(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_invocation(tenant_id:, actor_id:, id:, expected_version:, arguments: nil, schema: nil, status: nil)
        guard_tenant!(tenant_id)
        existing = get_invocation(tenant_id: tenant_id, id: id)
        next_schema = schema || existing[:payload]['schema']
        next_arguments = arguments || existing[:payload]['arguments']

        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          validate_schema!(schema: next_schema, arguments: next_arguments)
          updated_payload = existing[:payload].merge(
            'schema' => stringify_deep(next_schema),
            'arguments' => stringify_deep(next_arguments),
            'updated_by' => actor_id.to_s
          )
          updated_payload.delete('audit_checksum')
          updated_payload['audit_checksum'] = Chartwebprem::RuntimePrimitives.sha256_hex(updated_payload)
          updated_payload
        end

        updated = @repo.update_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          id: id,
          expected_version: expected_version,
          payload: payload,
          status: status || existing[:status]
        )
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      def approve_invocation(tenant_id:, actor_id:, id:, expected_version:, decision_note: nil)
        guard_tenant!(tenant_id)
        existing = get_invocation(tenant_id: tenant_id, id: id)
        ensure_pending_approval!(existing)

        if existing[:payload]['mutating'] && @degraded_registry.degraded?(tenant_id)
          return build_degraded_fallback(
            tenant_id: tenant_id,
            tool_name: existing[:payload]['tool_name'],
            latency_ms: 0.0
          )
        end

        transition_approval(
          tenant_id: tenant_id,
          actor_id: actor_id,
          existing: existing,
          expected_version: expected_version,
          target_state: 'approved',
          executed: true,
          decision_note: decision_note
        )
      end

      def reject_invocation(tenant_id:, actor_id:, id:, expected_version:, decision_note: nil)
        guard_tenant!(tenant_id)
        existing = get_invocation(tenant_id: tenant_id, id: id)
        ensure_pending_approval!(existing)

        transition_approval(
          tenant_id: tenant_id,
          actor_id: actor_id,
          existing: existing,
          expected_version: expected_version,
          target_state: 'rejected',
          executed: false,
          decision_note: decision_note
        )
      end

      def delete_invocation(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "MCP invocation #{id} not found" unless deleted

        # Immutable usage ledger: DELETE never refunds recorded usage.
        { deleted: true, id: id.to_s, feature_id: FEATURE_ID }
      end

      def total_usage(tenant_id:)
        @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
      end

      private

      def signing_secret!
        secret = @signing_secret_provider.call.to_s
        raise ArgumentError, 'Signing secret must be at least 32 bytes' if secret.bytesize < MIN_SECRET_BYTES

        secret
      end

      def guard_tenant!(tenant_id)
        raise Chartwebprem::RuntimePrimitives::RateLimitError, 'Rate limit exceeded' unless @rate_limiter.allow?(tenant_id)
        raise Chartwebprem::RuntimePrimitives::CircuitOpenError, 'Circuit breaker open' if @circuit_breaker.open?(tenant_id)
      end

      def validate_required_fields!(norm_schema, norm_args)
        Array(norm_schema['required']).each do |field|
          key = field.to_s
          next if norm_args.key?(key)

          raise Chartwebprem::RuntimePrimitives::ValidationError, "Missing required argument: #{key}"
        end
      end

      def validate_additional_properties!(norm_schema, properties, norm_args)
        return unless norm_schema['additionalProperties'] == false

        extra = norm_args.keys - properties.keys
        return if extra.empty?

        raise Chartwebprem::RuntimePrimitives::ValidationError, "Unexpected argument(s): #{extra.sort.join(', ')}"
      end

      def validate_property_values!(properties, norm_args)
        properties.each do |prop_name, prop_schema|
          next unless norm_args.key?(prop_name)
          next unless prop_schema.is_a?(Hash)

          value = norm_args[prop_name]
          validate_type!(prop_name, value, prop_schema['type']) if prop_schema.key?('type')
          validate_enum!(prop_name, value, prop_schema['enum']) if prop_schema.key?('enum')
        end
      end

      def validate_type!(prop_name, value, expected_type)
        type_str = expected_type.to_s
        unless SUPPORTED_TYPES.include?(type_str)
          raise Chartwebprem::RuntimePrimitives::ValidationError, "Unsupported schema type '#{type_str}' for #{prop_name}"
        end

        valid = type_matches?(type_str, value)
        return if valid

        raise Chartwebprem::RuntimePrimitives::ValidationError,
              "Argument '#{prop_name}' must be of type #{type_str}"
      end

      def type_matches?(type_str, value)
        case type_str
        when 'string' then value.is_a?(String)
        when 'integer' then value.is_a?(Integer)
        when 'number' then value.is_a?(Numeric)
        when 'boolean' then value.equal?(true) || value.equal?(false)
        when 'array' then value.is_a?(Array)
        when 'object' then value.is_a?(Hash)
        else false
        end
      end

      def validate_enum!(prop_name, value, allowed_values)
        return unless allowed_values.is_a?(Array)
        return if allowed_values.include?(value)

        raise Chartwebprem::RuntimePrimitives::ValidationError,
              "Argument '#{prop_name}' must be one of #{allowed_values.join(', ')}"
      end

      def validate_token_claims!(payload, tenant_id, tool_name, now)
        raise Chartwebprem::RuntimePrimitives::ForbiddenError, 'Capability token expired' if payload['exp'].to_i <= now.to_i
        if payload['tenant_id'].to_s != tenant_id.to_s
          raise Chartwebprem::RuntimePrimitives::ForbiddenError, 'Capability token tenant mismatch'
        end
        return if payload['tool_name'].to_s == tool_name.to_s

        raise Chartwebprem::RuntimePrimitives::ForbiddenError, 'Capability token tool mismatch'
      end

      def build_invocation_payload(tenant_id:, actor_id:, tool_name:, schema:, arguments:, token_claims:, mutating:, requires_approval:)
        degraded = @degraded_registry.degraded?(tenant_id)
        return { blocked: true } if degraded && mutating

        state = requires_approval ? 'pending_approval' : 'executed'
        body = {
          'contract_version' => CONTRACT_VERSION,
          'tool_name' => tool_name,
          'schema' => stringify_deep(schema),
          'arguments' => stringify_deep(arguments),
          'mutating' => mutating ? true : false,
          'requires_approval' => requires_approval ? true : false,
          'state' => state,
          'executed' => !requires_approval,
          'degraded_mode' => degraded,
          'capability_jti' => token_claims['jti'].to_s,
          'actor_id' => actor_id.to_s
        }
        body['audit_checksum'] = Chartwebprem::RuntimePrimitives.sha256_hex(body)
        { blocked: false, payload: body }
      end

      def ensure_pending_approval!(record)
        state = record[:payload]['state'].to_s
        return if state == 'pending_approval'

        raise Chartwebprem::RuntimePrimitives::ConflictError,
              "Invocation #{record[:id]} is in state '#{state}', expected 'pending_approval'"
      end

      def transition_approval(tenant_id:, actor_id:, existing:, expected_version:, target_state:, executed:, decision_note:)
        updated_payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          body = existing[:payload].merge(
            'state' => target_state,
            'executed' => executed,
            "#{target_state}_by" => actor_id.to_s,
            "#{target_state}_at" => Time.now.utc.iso8601,
            'decision_note' => decision_note.to_s
          )
          body.delete('audit_checksum')
          body['audit_checksum'] = Chartwebprem::RuntimePrimitives.sha256_hex(body)
          body
        end

        updated = @repo.update_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          id: existing[:id],
          expected_version: expected_version,
          payload: updated_payload,
          status: target_state
        )
        operation = target_state == 'approved' ? 'approve' : 'reject'
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: operation)
        build_envelope(record: updated, latency_ms: latency_ms, action: target_state)
      end

      def build_degraded_fallback(tenant_id:, tool_name:, latency_ms:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: SOURCE_URI,
          subject: tool_name,
          tenant_id: tenant_id,
          data: { action: 'blocked_degraded_mode', fallback: 'read_only', tool_name: tool_name, entity_key: ENTITY_KEY }
        )
        {
          feature_id: FEATURE_ID,
          entity_key: ENTITY_KEY,
          contract_version: CONTRACT_VERSION,
          blocked: true,
          degraded_mode: true,
          fallback: 'read_only',
          tool_name: tool_name,
          reason: 'Mutating tool blocked while tenant is in degraded mode',
          event: event,
          latency_ms: latency_ms
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: SOURCE_URI,
          subject: record[:id],
          tenant_id: record[:tenant_id],
          data: {
            action: action,
            version: record[:version],
            entity_key: ENTITY_KEY,
            contract_version: CONTRACT_VERSION,
            tool_name: record[:payload]['tool_name']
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

      def stringify_deep(obj)
        case obj
        when Hash
          obj.each_with_object({}) { |(k, v), out| out[k.to_s] = stringify_deep(v) }
        when Array
          obj.map { |item| stringify_deep(item) }
        else
          obj
        end
      end
    end
  end
end
