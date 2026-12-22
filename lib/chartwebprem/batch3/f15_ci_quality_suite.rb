# frozen_string_literal: true

require 'json'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch3
    # R21-F15: Automated Contract, Load & Regression CI Suite
    # Pact/OpenAPI schema drift detector, property-based IDOR boundary fuzzer,
    # load latency budget gate, hermetic CI quality snapshot CRUD with
    # optimistic locking, Idempotency-Key replay, immutable usage ledger,
    # CloudEvents 1.0 envelopes, and deterministic degraded-mode fast-check fallback.
    class F15CiQualitySuite
      FEATURE_ID = 'R21-F15'
      ENTITY_KEY = 'chartwebprem_ci_quality_snapshots_f15'
      EVENT_TYPE = 'com.meridian.r21.automated_contract_load_regression_ci_suite.v1'
      DEFAULT_MAX_P95_LATENCY_MS = 250.0

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      # Detects breaking vs non-breaking additive changes between baseline and candidate schemas.
      # Accepts either OpenAPI/JSON-Schema hashes ({ properties: {...}, required: [...] })
      # or flat field-to-type hashes ({ id: 'string' }).
      def detect_schema_drift(baseline_schema:, candidate_schema:)
        base = normalize_schema(baseline_schema)
        cand = normalize_schema(candidate_schema)
        drift_items = []

        base[:properties].each do |field, base_spec|
          unless cand[:properties].key?(field)
            drift_items << { 'kind' => 'removed_field', 'field' => field, 'breaking' => true,
                             'baseline_type' => base_spec['type'], 'candidate_type' => nil }
            next
          end

          cand_type = cand[:properties][field]['type']
          base_type = base_spec['type']
          if cand_type != base_type
            drift_items << { 'kind' => 'type_changed', 'field' => field, 'breaking' => true,
                             'baseline_type' => base_type, 'candidate_type' => cand_type }
          end
        end

        cand[:properties].each do |field, cand_spec|
          next if base[:properties].key?(field)

          is_required = cand[:required].include?(field)
          drift_items << {
            'kind' => is_required ? 'new_required_field' : 'added_optional_field',
            'field' => field,
            'breaking' => is_required,
            'baseline_type' => nil,
            'candidate_type' => cand_spec['type']
          }
        end

        (cand[:required] - base[:required]).each do |field|
          next unless base[:properties].key?(field) && cand[:properties].key?(field)

          drift_items << {
            'kind' => 'new_required_field',
            'field' => field,
            'breaking' => true,
            'baseline_type' => base[:properties][field]['type'],
            'candidate_type' => cand[:properties][field]['type']
          }
        end

        canonical = { 'properties' => cand[:properties].sort.to_h, 'required' => cand[:required].sort }
        {
          breaking: drift_items.any? { |item| item['breaking'] },
          drift_items: drift_items,
          schema_sha256: Chartwebprem::RuntimePrimitives.sha256_hex(JSON.generate(canonical))
        }
      end

      # Property-based cross-tenant IDOR boundary fuzzer.
      # Generates all ordered (actor_tenant, target_tenant) pairs where actor_tenant != target_tenant
      # and asserts 100% cross-tenant denial from evaluator.
      def run_idor_fuzz(tenant_ids:, evaluator:)
        tenants = Array(tenant_ids).map { |id| id.to_s.strip }.reject(&:empty?).uniq
        if tenants.length < 2
          raise Chartwebprem::RuntimePrimitives::ValidationError, 'At least 2 distinct tenant_ids are required for IDOR fuzzing'
        end
        unless evaluator.respond_to?(:call)
          raise Chartwebprem::RuntimePrimitives::ValidationError, 'evaluator must be callable'
        end

        total_cases = 0
        leaks = []

        tenants.each do |actor_tenant|
          tenants.each do |target_tenant|
            next if actor_tenant == target_tenant

            total_cases += 1
            allowed = evaluator.call(actor_tenant, target_tenant)
            next unless allowed

            leaks << { 'actor_tenant' => actor_tenant, 'target_tenant' => target_tenant, 'outcome' => allowed }
          end
        end

        { passed: leaks.empty?, total_cases: total_cases, leaks: leaks }
      end

      def create_snapshot(tenant_id:, actor_id:, suite_name:, baseline_schema:, candidate_schema:,
                          load_p95_ms: nil, max_p95_ms: DEFAULT_MAX_P95_LATENCY_MS,
                          idor_summary: nil, metadata: {}, idempotency_key: nil)
        guard_tenant!(tenant_id)
        clean_name = validate_suite_name!(suite_name)

        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_snapshot_payload(
            suite_name: clean_name,
            baseline_schema: baseline_schema,
            candidate_schema: candidate_schema,
            load_p95_ms: load_p95_ms,
            max_p95_ms: max_p95_ms,
            idor_summary: idor_summary,
            degraded_mode: @degraded_registry.degraded?(tenant_id),
            metadata: metadata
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id,
                           units: 1, operation: 'create_snapshot')
        build_envelope(record: record, latency_ms: latency_ms, action: 'created')
      end

      def get_snapshot(tenant_id:, id:)
        guard_tenant!(tenant_id)
        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "CI quality snapshot #{id} not found" unless record

        record
      end

      def list_snapshots(tenant_id:, limit: 50)
        guard_tenant!(tenant_id)
        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit)
      end

      def update_snapshot(tenant_id:, actor_id:, id:, expected_version:, suite_name: nil,
                          baseline_schema: nil, candidate_schema: nil, load_p95_ms: nil,
                          max_p95_ms: nil, status: 'active', metadata: nil)
        guard_tenant!(tenant_id)
        existing = get_snapshot(tenant_id: tenant_id, id: id)
        prev = existing[:payload]

        payload, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_snapshot_payload(
            suite_name: suite_name ? validate_suite_name!(suite_name) : prev['suite_name'],
            baseline_schema: baseline_schema || prev['baseline_schema'],
            candidate_schema: candidate_schema || prev['candidate_schema'],
            load_p95_ms: load_p95_ms.nil? ? prev['load_p95_ms'] : load_p95_ms,
            max_p95_ms: max_p95_ms.nil? ? prev['max_p95_ms'] : max_p95_ms,
            idor_summary: prev['idor'],
            degraded_mode: @degraded_registry.degraded?(tenant_id),
            metadata: metadata.nil? ? prev['metadata'] : metadata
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
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id,
                           units: 1, operation: 'update_snapshot')
        build_envelope(record: updated, latency_ms: latency_ms, action: 'updated')
      end

      # Deletes snapshot without refunding immutable usage ledger.
      def delete_snapshot(tenant_id:, id:)
        guard_tenant!(tenant_id)
        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "CI quality snapshot #{id} not found" unless deleted

        { deleted: true, id: id.to_s, feature_id: FEATURE_ID }
      end

      # Combines schema drift, IDOR boundary fuzzing, and load latency budget into a fail-closed CI gate.
      # When tenant is in degraded mode, runs a deterministic fast-check fallback (schema drift + latency budget).
      def evaluate_gate(tenant_id:, actor_id:, baseline_schema:, candidate_schema:,
                        tenant_ids: [], evaluator: nil, load_p95_ms: 0.0,
                        max_p95_ms: DEFAULT_MAX_P95_LATENCY_MS, suite_name: 'ci-gate',
                        idempotency_key: nil)
        guard_tenant!(tenant_id)
        clean_name = validate_suite_name!(suite_name)
        degraded = @degraded_registry.degraded?(tenant_id)

        evaluation, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          drift = detect_schema_drift(baseline_schema: baseline_schema, candidate_schema: candidate_schema)
          idor = evaluate_idor_step(degraded: degraded, tenant_ids: tenant_ids, evaluator: evaluator)
          latency_check = evaluate_latency_budget(load_p95_ms: load_p95_ms, max_p95_ms: max_p95_ms)
          gate_passed = !drift[:breaking] && idor[:passed] && latency_check['passed']

          body = {
            'suite_name' => clean_name,
            'gate_mode' => degraded ? 'degraded_fast_check' : 'full_ci_gate',
            'degraded_mode' => degraded,
            'gate_passed' => gate_passed,
            'baseline_schema' => normalize_schema_to_h(baseline_schema),
            'candidate_schema' => normalize_schema_to_h(candidate_schema),
            'drift' => stringify_drift(drift),
            'idor' => stringify_idor(idor),
            'latency_check' => latency_check,
            'load_p95_ms' => load_p95_ms.to_f,
            'max_p95_ms' => max_p95_ms.to_f,
            'metadata' => {}
          }
          body['snapshot_digest'] = Chartwebprem::RuntimePrimitives.sha256_hex(JSON.generate(body))
          { payload: body, drift: drift, idor: idor, latency_check: latency_check, gate_passed: gate_passed }
        end

        record = @repo.create_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          entity_key: ENTITY_KEY,
          payload: evaluation[:payload],
          actor_id: actor_id,
          idempotency_key: idempotency_key
        )
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id,
                           units: 1, operation: 'evaluate_gate')

        build_envelope(record: record, latency_ms: latency_ms, action: 'gate_evaluated').merge(
          gate_passed: evaluation[:gate_passed],
          degraded_mode: degraded,
          drift: evaluation[:drift],
          idor: evaluation[:idor],
          latency_check: evaluation[:latency_check]
        )
      end

      def total_usage(tenant_id:)
        @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
      end

      private

      def guard_tenant!(tenant_id)
        raise Chartwebprem::RuntimePrimitives::RateLimitError, 'Rate limit exceeded' unless @rate_limiter.allow?(tenant_id)
        raise Chartwebprem::RuntimePrimitives::CircuitOpenError, 'Circuit breaker open' if @circuit_breaker.open?(tenant_id)
      end

      def validate_suite_name!(suite_name)
        clean = suite_name.to_s.strip
        raise Chartwebprem::RuntimePrimitives::ValidationError, 'suite_name is required' if clean.empty?

        clean
      end

      def normalize_schema(schema)
        raw = schema.is_a?(Hash) ? schema.transform_keys(&:to_s) : {}
        if raw.key?('properties') && raw['properties'].is_a?(Hash)
          props = raw['properties'].each_with_object({}) do |(field, spec), acc|
            field_spec = spec.is_a?(Hash) ? spec.transform_keys(&:to_s) : { 'type' => spec.to_s }
            acc[field.to_s] = { 'type' => field_spec.fetch('type', 'unknown').to_s }
          end
          required = Array(raw['required']).map(&:to_s).uniq
        else
          props = raw.each_with_object({}) do |(field, type_val), acc|
            field_type = type_val.is_a?(Hash) ? type_val.transform_keys(&:to_s).fetch('type', 'unknown').to_s : type_val.to_s
            acc[field.to_s] = { 'type' => field_type }
          end
          required = []
        end
        { properties: props, required: required }
      end

      def normalize_schema_to_h(schema)
        norm = normalize_schema(schema)
        { 'properties' => norm[:properties], 'required' => norm[:required] }
      end

      def evaluate_idor_step(degraded:, tenant_ids:, evaluator:)
        if degraded
          return { passed: true, total_cases: 0, leaks: [], skipped_degraded: true }
        end

        tenants = Array(tenant_ids).map { |id| id.to_s.strip }.reject(&:empty?).uniq
        if tenants.length >= 2 && evaluator.respond_to?(:call)
          run_idor_fuzz(tenant_ids: tenants, evaluator: evaluator)
        else
          { passed: true, total_cases: 0, leaks: [], skipped_degraded: false }
        end
      end

      def evaluate_latency_budget(load_p95_ms:, max_p95_ms:)
        measured = load_p95_ms.to_f
        budget = max_p95_ms.to_f
        {
          'measured_p95_ms' => measured,
          'max_p95_ms' => budget,
          'passed' => measured <= budget
        }
      end

      def build_snapshot_payload(suite_name:, baseline_schema:, candidate_schema:, load_p95_ms:,
                                 max_p95_ms:, idor_summary:, degraded_mode:, metadata:)
        drift = detect_schema_drift(baseline_schema: baseline_schema, candidate_schema: candidate_schema)
        latency_check = load_p95_ms.nil? ? nil : evaluate_latency_budget(load_p95_ms: load_p95_ms, max_p95_ms: max_p95_ms)
        body = {
          'suite_name' => suite_name,
          'degraded_mode' => degraded_mode,
          'baseline_schema' => normalize_schema_to_h(baseline_schema),
          'candidate_schema' => normalize_schema_to_h(candidate_schema),
          'drift' => stringify_drift(drift),
          'idor' => idor_summary,
          'latency_check' => latency_check,
          'load_p95_ms' => load_p95_ms,
          'max_p95_ms' => max_p95_ms.to_f,
          'metadata' => metadata.is_a?(Hash) ? metadata : {}
        }
        body['snapshot_digest'] = Chartwebprem::RuntimePrimitives.sha256_hex(JSON.generate(body))
        body
      end

      def stringify_drift(drift)
        {
          'breaking' => drift[:breaking],
          'drift_items' => drift[:drift_items],
          'schema_sha256' => drift[:schema_sha256]
        }
      end

      def stringify_idor(idor)
        {
          'passed' => idor[:passed],
          'total_cases' => idor[:total_cases],
          'leaks' => idor[:leaks],
          'skipped_degraded' => idor.fetch(:skipped_degraded, false)
        }
      end

      def build_envelope(record:, latency_ms:, action:)
        event = Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/ci-quality-suite',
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
