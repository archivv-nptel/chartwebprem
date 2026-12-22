# frozen_string_literal: true

require 'json'
require_relative '../../chartwebprem'
require_relative '../auth_guard'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch1
    # R21-F05: R26 CRM Account Context Sidebar domain service.
    # Persists all state through the injected repository (zero volatile in-memory stores).
    # Enforces DAG validation, HMAC-SHA256 digest verification, AES-256-GCM field encryption,
    # tamper-evident SHA-256 audit chains, optimistic locking, idempotency, and fail-closed checks.
    class F05CrmSidebar
      FEATURE_ID = 'r21_f05_crm_sidebar'
      ENTITY_KEY = 'chartwebprem_core_f05_state_f05'
      CLOUD_EVENT_TYPE = 'com.meridian.r21.r26_crm_account_context_sidebar.v1'
      CLOUD_EVENT_SOURCE = '/api/v2/chartwebprem/crm_sidebar'
      SLA_CACHED_MS = 12
      SLA_COLD_MS = 45
      GENESIS_HASH = ('0' * 64).freeze
      MIN_SECRET_BYTES = 32
      ALLOWED_RULE_ACTIONS = %w[allow deny enrich redact highlight route].freeze
      DEFAULT_SENSITIVE_FIELDS = %w[tax_id billing_email ssn api_key secret_token].freeze

      def initialize(repo:, signing_secret_provider: nil, rate_limiter: nil, circuit_breaker: nil)
        raise ArgumentError, 'repo must be provided' unless repo

        @repo = repo
        @signing_secret_provider = signing_secret_provider || -> { ENV['CHARTWEBPREM_SIGNING_SECRET'].to_s }
        @rate_limiter = rate_limiter || RuntimePrimitives::TenantRateLimiter.new
        @circuit_breaker = circuit_breaker || RuntimePrimitives::TenantCircuitBreaker.new
      end

      def create_profile(tenant_id:, actor_id:, account_ref:, fields: {}, rules: {}, idempotency_key: nil)
        check_resilience!(tenant_id)
        ref = validate_account_ref!(account_ref)
        normalized_rules = validate_rules!(rules)
        payload = build_signed_payload(ref, fields, normalized_rules)
        record = persist_created_state(tenant_id, actor_id, payload, idempotency_key)
        record_side_effects(tenant_id, actor_id, 'create_profile', { id: record[:id], account_ref: ref })
        format_result(record, tenant_id, 'create_profile')
      end

      def get_profile(tenant_id:, id:, decrypt_sensitive: false)
        check_resilience!(tenant_id)
        record = fetch_verified_state!(tenant_id, id)
        format_profile(record, decrypt_sensitive: decrypt_sensitive)
      end

      def list_profiles(tenant_id:, limit: 50)
        check_resilience!(tenant_id)
        rows = @repo.list_states(tenant_id: tenant_id.to_s, feature_id: FEATURE_ID, limit: limit.to_i)
        rows.each { |row| verify_record_digest!(row) }
        { profiles: rows.map { |row| format_profile(row) }, sla: sla_metadata }
      end

      def update_profile(tenant_id:, actor_id:, id:, expected_version:, fields: nil, rules: nil, status: nil)
        check_resilience!(tenant_id)
        current = fetch_verified_state!(tenant_id, id)
        payload = merge_signed_payload(current[:payload], fields, rules)
        updated = @repo.update_state(
          tenant_id: tenant_id.to_s, feature_id: FEATURE_ID, id: id.to_s,
          expected_version: expected_version.to_i, payload: payload, status: status
        )
        record_side_effects(tenant_id, actor_id, 'update_profile', { id: updated[:id], version: updated[:version] })
        format_result(updated, tenant_id, 'update_profile')
      end

      def delete_profile(tenant_id:, actor_id:, id:)
        check_resilience!(tenant_id)
        fetch_verified_state!(tenant_id, id)
        @repo.delete_state(tenant_id: tenant_id.to_s, feature_id: FEATURE_ID, id: id.to_s)
        append_audit(tenant_id, actor_id, 'delete_profile', { id: id.to_s })
        {
          deleted: true,
          id: id.to_s,
          usage_total: @repo.total_usage(tenant_id: tenant_id.to_s, feature_id: FEATURE_ID),
          cloud_event: build_cloud_event(tenant_id, id.to_s, { op: 'delete_profile' }),
          sla: sla_metadata
        }
      end

      def evaluate_rules(tenant_id:, actor_id:, id:, context: {})
        check_resilience!(tenant_id)
        record = fetch_verified_state!(tenant_id, id)
        rules = validate_rules!(record[:payload]['rules'] || {})
        evaluation = run_dag_evaluation(rules, context)
        record_side_effects(tenant_id, actor_id, 'evaluate_rules', { id: record[:id], decision: evaluation[:decision] })
        evaluation.merge(
          profile_id: record[:id],
          digest_verified: true,
          cloud_event: build_cloud_event(tenant_id, record[:id], { op: 'evaluate_rules', decision: evaluation[:decision] }),
          sla: sla_metadata
        )
      end

      def verify_audit_chain(tenant_id:)
        check_resilience!(tenant_id)
        entries = @repo.list_audit_chain(tenant_id: tenant_id.to_s, feature_id: FEATURE_ID)
        expected_prev = GENESIS_HASH
        entries.each_with_index do |entry, idx|
          reason = audit_entry_error(tenant_id, entry, expected_prev)
          return { valid: false, checked: idx + 1, broken_at_id: entry[:id], reason: reason } if reason

          expected_prev = entry[:entry_hash].to_s
        end
        { valid: true, checked: entries.length, head_hash: expected_prev, sla: sla_metadata }
      end

      def verify_digest(body_hash, digest)
        expected = RuntimePrimitives.hmac_sha256(signing_secret!, canonical_json(body_hash))
        AuthGuard.secure_compare(expected, digest.to_s)
      end

      private

      def check_resilience!(tenant_id)
        tid = tenant_id.to_s
        raise RuntimePrimitives::CircuitOpenError, 'Tenant circuit breaker is open' if @circuit_breaker.open?(tid)
        raise RuntimePrimitives::RateLimitError, 'Tenant rate limit exceeded' unless @rate_limiter.allow?(tid)
      end

      def signing_secret!
        secret = @signing_secret_provider.call.to_s
        raise ArgumentError, 'CHARTWEBPREM_SIGNING_SECRET must be at least 32 bytes' if secret.bytesize < MIN_SECRET_BYTES

        secret
      end

      def validate_account_ref!(account_ref)
        ref = account_ref.to_s.strip
        raise RuntimePrimitives::ValidationError, 'account_ref is required' if ref.empty?

        ref
      end

      def validate_rules!(rules)
        raw = rules.is_a?(Hash) ? rules : {}
        nodes = Array(raw['nodes'] || raw[:nodes]).map { |node| normalize_node(node) }
        edges = Array(raw['edges'] || raw[:edges]).map { |edge| normalize_edge(edge) }
        node_ids = nodes.map { |node| node['id'] }
        order = RuntimePrimitives.validate_dag!(nodes: node_ids, edges: edges)
        { 'nodes' => nodes, 'edges' => edges, 'order' => order }
      end

      def normalize_node(node)
        raw = node.is_a?(Hash) ? node : {}
        action = (raw['action'] || raw[:action]).to_s.downcase
        raise RuntimePrimitives::ValidationError, "Unsupported rule action: #{action}" unless ALLOWED_RULE_ACTIONS.include?(action)

        {
          'id' => (raw['id'] || raw[:id]).to_s,
          'action' => action,
          'condition_key' => raw['condition_key'] || raw[:condition_key],
          'condition_equals' => raw['condition_equals'] || raw[:condition_equals],
          'value' => raw['value'] || raw[:value]
        }
      end

      def normalize_edge(edge)
        raw = edge.is_a?(Hash) ? edge : {}
        { 'from' => (raw['from'] || raw[:from]).to_s, 'to' => (raw['to'] || raw[:to]).to_s }
      end

      def build_signed_payload(account_ref, fields, rules)
        plain, encrypted = partition_and_encrypt_fields(fields)
        core = { 'account_ref' => account_ref, 'fields' => plain, 'encrypted_fields' => encrypted, 'rules' => rules }
        core.merge('digest' => RuntimePrimitives.hmac_sha256(signing_secret!, canonical_json(core)))
      end

      def merge_signed_payload(existing, fields, rules)
        next_fields = fields.nil? ? existing['fields'] : fields
        next_rules = rules.nil? ? existing['rules'] : validate_rules!(rules)
        plain, encrypted = partition_and_encrypt_fields(next_fields)
        merged_enc = (existing['encrypted_fields'] || {}).merge(encrypted)
        core = { 'account_ref' => existing['account_ref'], 'fields' => plain,
                 'encrypted_fields' => merged_enc, 'rules' => next_rules }
        core.merge('digest' => RuntimePrimitives.hmac_sha256(signing_secret!, canonical_json(core)))
      end

      def partition_and_encrypt_fields(fields)
        plain = {}
        encrypted = {}
        secret = signing_secret!
        (fields || {}).each do |key, value|
          k = key.to_s
          if DEFAULT_SENSITIVE_FIELDS.include?(k)
            encrypted[k] = RuntimePrimitives.encrypt_aes_gcm(secret, value.to_s)
          else
            plain[k] = value
          end
        end
        [plain, encrypted]
      end

      def decrypt_fields(encrypted_fields)
        secret = signing_secret!
        (encrypted_fields || {}).each_with_object({}) do |(key, envelope), memo|
          memo[key] = RuntimePrimitives.decrypt_aes_gcm(secret, envelope)
        end
      end

      def verify_record_digest!(record)
        payload = record[:payload]
        digest = payload['digest'].to_s
        core = payload.except('digest')
        return true if verify_digest(core, digest)

        raise RuntimePrimitives::ForbiddenError, "Digest verification failed for profile #{record[:id]}"
      end

      def fetch_verified_state!(tenant_id, id)
        record = @repo.find_state(tenant_id: tenant_id.to_s, feature_id: FEATURE_ID, id: id.to_s)
        raise RuntimePrimitives::NotFoundError, "CRM sidebar profile #{id} not found" unless record

        verify_record_digest!(record)
        record
      end

      def persist_created_state(tenant_id, actor_id, payload, idempotency_key)
        @repo.create_state(
          tenant_id: tenant_id.to_s, feature_id: FEATURE_ID, entity_key: ENTITY_KEY,
          payload: payload, actor_id: actor_id.to_s, idempotency_key: idempotency_key
        )
      end

      def run_dag_evaluation(rules, context)
        ctx = stringify_keys(context)
        by_id = rules['nodes'].each_with_object({}) { |node, memo| memo[node['id']] = node }
        matched = rules['order'].filter_map { |node_id| evaluate_node(by_id[node_id], ctx) }
        decision = matched.any? { |rule| rule['action'] == 'deny' } ? 'deny' : 'allow'
        { evaluation_order: rules['order'], matched_rules: matched, decision: decision }
      end

      def evaluate_node(node, ctx)
        return nil unless node

        cond_key = node['condition_key']
        return node if cond_key.nil? || cond_key.to_s.empty?
        return node if ctx[cond_key.to_s].to_s == node['condition_equals'].to_s

        nil
      end

      def audit_entry_error(tenant_id, entry, expected_prev)
        return 'prev_hash_mismatch' unless AuthGuard.secure_compare(entry[:prev_hash].to_s, expected_prev)

        body = JSON.generate({ prev_hash: entry[:prev_hash].to_s, tenant_id: tenant_id.to_s, feature_id: FEATURE_ID,
                               actor_id: entry[:actor_id].to_s, action: entry[:action].to_s,
                               payload: entry[:payload], created_at: entry[:created_at].to_s })
        computed_hash = RuntimePrimitives.sha256_hex(body)
        return 'entry_hash_mismatch' unless AuthGuard.secure_compare(computed_hash, entry[:entry_hash].to_s)

        computed_sig = RuntimePrimitives.hmac_sha256(signing_secret!, entry[:entry_hash].to_s)
        return 'signature_mismatch' unless AuthGuard.secure_compare(computed_sig, entry[:signature].to_s)

        nil
      end

      def record_side_effects(tenant_id, actor_id, operation, payload)
        append_audit(tenant_id, actor_id, operation, payload)
        @repo.record_usage(
          tenant_id: tenant_id.to_s, feature_id: FEATURE_ID,
          actor_id: actor_id.to_s, units: 1, operation: operation
        )
      end

      def append_audit(tenant_id, actor_id, action, payload)
        @repo.append_audit(
          tenant_id: tenant_id.to_s, feature_id: FEATURE_ID, actor_id: actor_id.to_s,
          action: action, payload: payload, signing_secret: signing_secret!
        )
      end

      def format_result(record, tenant_id, operation)
        {
          profile: format_profile(record),
          digest: record[:payload]['digest'],
          cloud_event: build_cloud_event(tenant_id, record[:id], { op: operation, version: record[:version] }),
          sla: sla_metadata
        }
      end

      def format_profile(record, decrypt_sensitive: false)
        payload = record[:payload]
        result = {
          id: record[:id],
          tenant_id: record[:tenant_id],
          entity_key: record[:entity_key],
          version: record[:version],
          status: record[:status],
          account_ref: payload['account_ref'],
          fields: payload['fields'] || {},
          encrypted_field_keys: (payload['encrypted_fields'] || {}).keys,
          rules: payload['rules'] || {},
          digest: payload['digest']
        }
        result[:decrypted_fields] = decrypt_fields(payload['encrypted_fields']) if decrypt_sensitive
        result
      end

      def build_cloud_event(tenant_id, subject, data)
        RuntimePrimitives.cloud_event(
          type: CLOUD_EVENT_TYPE, source: CLOUD_EVENT_SOURCE,
          subject: subject, tenant_id: tenant_id, data: data
        )
      end

      def sla_metadata
        { p99_cached_ms: SLA_CACHED_MS, p99_cold_ms: SLA_COLD_MS }
      end

      def canonical_json(obj)
        JSON.generate(canonicalize(obj))
      end

      def canonicalize(obj)
        case obj
        when Hash
          obj.keys.map(&:to_s).sort.each_with_object({}) { |key, memo| memo[key] = canonicalize(obj[key] || obj[key.to_sym]) }
        when Array
          obj.map { |item| canonicalize(item) }
        else
          obj
        end
      end

      def stringify_keys(hash)
        (hash || {}).each_with_object({}) { |(k, v), memo| memo[k.to_s] = v }
      end
    end
  end
end
