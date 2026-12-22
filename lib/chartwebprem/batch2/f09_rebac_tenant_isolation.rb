# frozen_string_literal: true

require 'json'
require_relative '../../chartwebprem'
require_relative '../runtime_primitives'

module Chartwebprem
  module Batch2
    # R21-F09: R22 Authzed ReBAC & Tenant Isolation
    # Authzed ReBAC tuple store & graph evaluator with strict OWN-19 schema validation,
    # fail-closed cross-tenant IDOR detection & reliability incident logging, transitive
    # permission evaluation with cycle protection, per-tenant sliding-window circuit breaker
    # (5 failures / 30s), adaptive token-bucket rate limiter, and SHA-256 transactional outbox replay.
    class F09RebacTenantIsolation
      FEATURE_ID = 'R21-F09'
      ENTITY_KEY = 'chartwebprem_reliability_incidents_f09'
      EVENT_TYPE = 'com.meridian.r21.r22_authzed_rebac_tenant_isolation.v1'
      CONTRACT_VERSION = 'contracts.auth.rebac.grpc.v1'
      MAX_TRAVERSAL_DEPTH = 16
      OWN19_TOKEN_PATTERN = /\A[a-zA-Z0-9][a-zA-Z0-9._:#\-\/]{0,127}\z/

      def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
        @repo = repo
        @circuit_breaker = circuit_breaker || Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
        @rate_limiter = rate_limiter || Chartwebprem::RuntimePrimitives::TenantRateLimiter.new
        @degraded_registry = degraded_registry || Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
      end

      def create_policy(tenant_id:, actor_id:, subject:, relation:, object_type:, object_id:,
                        requested_tenant_id: nil, idempotency_key: nil)
        guard_tenant!(tenant_id)
        enforce_tenant_isolation!(tenant_id: tenant_id, requested_tenant_id: requested_tenant_id,
                                  actor_id: actor_id, operation: 'create_policy')

        tuple, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_policy_payload(
            tenant_id: tenant_id,
            subject: subject,
            relation: relation,
            object_type: object_type,
            object_id: object_id
          )
        end

        record = @repo.create_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          entity_key: ENTITY_KEY,
          payload: tuple,
          actor_id: actor_id,
          idempotency_key: idempotency_key
        )
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'create_policy')
        @circuit_breaker.record_success(tenant_id)
        build_envelope(record: record, latency_ms: latency_ms, action: 'policy_created')
      rescue Chartwebprem::RuntimePrimitives::RateLimitError, Chartwebprem::RuntimePrimitives::CircuitOpenError,
             Chartwebprem::RuntimePrimitives::ForbiddenError
        raise
      rescue StandardError
        @circuit_breaker.record_failure(tenant_id)
        raise
      end

      def get_policy(tenant_id:, id:, requested_tenant_id: nil, actor_id: 'system')
        guard_tenant!(tenant_id)
        enforce_tenant_isolation!(tenant_id: tenant_id, requested_tenant_id: requested_tenant_id,
                                  actor_id: actor_id, operation: 'get_policy')

        record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Policy #{id} not found" unless record && policy_record?(record)

        record
      end

      def list_policies(tenant_id:, limit: 50, requested_tenant_id: nil, actor_id: 'system')
        guard_tenant!(tenant_id)
        enforce_tenant_isolation!(tenant_id: tenant_id, requested_tenant_id: requested_tenant_id,
                                  actor_id: actor_id, operation: 'list_policies')

        @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit).select { |r| policy_record?(r) }
      end

      def update_policy(tenant_id:, actor_id:, id:, expected_version:, subject:, relation:, object_type:, object_id:,
                        requested_tenant_id: nil)
        guard_tenant!(tenant_id)
        enforce_tenant_isolation!(tenant_id: tenant_id, requested_tenant_id: requested_tenant_id,
                                  actor_id: actor_id, operation: 'update_policy')

        tuple, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          build_policy_payload(
            tenant_id: tenant_id,
            subject: subject,
            relation: relation,
            object_type: object_type,
            object_id: object_id
          )
        end

        updated = @repo.update_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          id: id,
          expected_version: expected_version,
          payload: tuple
        )
        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: actor_id, units: 1, operation: 'update_policy')
        @circuit_breaker.record_success(tenant_id)
        build_envelope(record: updated, latency_ms: latency_ms, action: 'policy_updated')
      rescue Chartwebprem::RuntimePrimitives::RateLimitError, Chartwebprem::RuntimePrimitives::CircuitOpenError,
             Chartwebprem::RuntimePrimitives::ForbiddenError, Chartwebprem::RuntimePrimitives::ConflictError,
             Chartwebprem::RuntimePrimitives::NotFoundError
        raise
      rescue StandardError
        @circuit_breaker.record_failure(tenant_id)
        raise
      end

      def delete_policy(tenant_id:, id:, requested_tenant_id: nil, actor_id: 'system')
        guard_tenant!(tenant_id)
        enforce_tenant_isolation!(tenant_id: tenant_id, requested_tenant_id: requested_tenant_id,
                                  actor_id: actor_id, operation: 'delete_policy')

        deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
        raise Chartwebprem::RuntimePrimitives::NotFoundError, "Policy #{id} not found" unless deleted

        # Immutable usage ledger: deleting a policy never refunds recorded usage.
        { deleted: true, id: id.to_s, feature_id: FEATURE_ID, contract_version: CONTRACT_VERSION }
      end

      def check_permission(tenant_id:, subject:, relation:, object_type:, object_id:,
                           requested_tenant_id: nil, actor_id: nil)
        guard_tenant!(tenant_id)
        effective_actor = (actor_id || subject).to_s

        if cross_tenant_request?(tenant_id: tenant_id, requested_tenant_id: requested_tenant_id)
          incident = record_reliability_incident(
            tenant_id: tenant_id,
            requested_tenant_id: requested_tenant_id,
            actor_id: effective_actor,
            operation: 'check_permission',
            reason: 'cross_tenant_idor_denied'
          )
          event = build_cloud_event(
            subject: incident[:id],
            tenant_id: tenant_id,
            data: { action: 'cross_tenant_idor_denied', incident_id: incident[:id], entity_key: ENTITY_KEY }
          )
          return {
            allowed: false,
            direct: false,
            reason: 'cross_tenant_idor_denied',
            tenant_id: tenant_id.to_s,
            requested_tenant_id: requested_tenant_id.to_s,
            incident_id: incident[:id],
            feature_id: FEATURE_ID,
            contract_version: CONTRACT_VERSION,
            event: event
          }
        end

        validated = validate_own19_tuple!(
          tenant_id: tenant_id,
          subject: subject,
          relation: relation,
          object_type: object_type,
          object_id: object_id
        )

        evaluation, latency_ms = Chartwebprem::RuntimePrimitives.measure_ms do
          evaluate_graph(tenant_id: tenant_id, target: validated)
        end

        @repo.record_usage(tenant_id: tenant_id, feature_id: FEATURE_ID, actor_id: effective_actor, units: 1, operation: 'check_permission')
        @circuit_breaker.record_success(tenant_id)
        event = build_cloud_event(
          subject: "#{validated['object_type']}:#{validated['object_id']}",
          tenant_id: tenant_id,
          data: {
            action: evaluation[:allowed] ? 'permission_allowed' : 'permission_denied',
            subject: validated['subject'],
            relation: validated['relation'],
            direct: evaluation[:direct],
            depth: evaluation[:depth]
          }
        )
        evaluation.merge(
          tenant_id: tenant_id.to_s,
          feature_id: FEATURE_ID,
          contract_version: CONTRACT_VERSION,
          latency_ms: latency_ms,
          event: event
        )
      end

      def replay_outbox(tenant_id:)
        guard_tenant!(tenant_id)
        records = @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: 1000)
        items = records.map do |record|
          payload = record[:payload] || {}
          body = payload['tuple'] || payload['incident'] || {}
          expected_checksum = payload['payload_sha256'].to_s
          computed_checksum = Chartwebprem::RuntimePrimitives.sha256_hex(canonical_json(body))
          valid = !expected_checksum.empty? && expected_checksum == computed_checksum
          {
            id: record[:id],
            record_kind: payload['record_kind'].to_s,
            version: record[:version],
            checksum_valid: valid,
            payload_sha256: computed_checksum,
            event: build_cloud_event(
              subject: record[:id],
              tenant_id: tenant_id,
              data: { action: 'outbox_replayed', record_kind: payload['record_kind'].to_s, checksum_valid: valid }
            )
          }
        end

        valid_count = items.count { |i| i[:checksum_valid] }
        {
          feature_id: FEATURE_ID,
          contract_version: CONTRACT_VERSION,
          tenant_id: tenant_id.to_s,
          replayed_count: items.length,
          valid_count: valid_count,
          corrupted_count: items.length - valid_count,
          items: items
        }
      end

      def total_usage(tenant_id:)
        @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
      end

      private

      def guard_tenant!(tenant_id)
        raise Chartwebprem::RuntimePrimitives::RateLimitError, 'Rate limit exceeded' unless @rate_limiter.allow?(tenant_id)
        raise Chartwebprem::RuntimePrimitives::CircuitOpenError, 'Circuit breaker open' if @circuit_breaker.open?(tenant_id)
      end

      def cross_tenant_request?(tenant_id:, requested_tenant_id:)
        return false if requested_tenant_id.nil? || requested_tenant_id.to_s.strip.empty?

        requested_tenant_id.to_s != tenant_id.to_s
      end

      def enforce_tenant_isolation!(tenant_id:, requested_tenant_id:, actor_id:, operation:)
        return unless cross_tenant_request?(tenant_id: tenant_id, requested_tenant_id: requested_tenant_id)

        record_reliability_incident(
          tenant_id: tenant_id,
          requested_tenant_id: requested_tenant_id,
          actor_id: actor_id,
          operation: operation,
          reason: 'cross_tenant_idor_denied'
        )
        raise Chartwebprem::RuntimePrimitives::ForbiddenError,
              "Cross-tenant access denied: requested #{requested_tenant_id} does not match #{tenant_id}"
      end

      def record_reliability_incident(tenant_id:, requested_tenant_id:, actor_id:, operation:, reason:)
        incident = {
          'tenant_id' => tenant_id.to_s,
          'requested_tenant_id' => requested_tenant_id.to_s,
          'actor_id' => actor_id.to_s,
          'operation' => operation.to_s,
          'reason' => reason.to_s,
          'severity' => 'high',
          'contract_version' => CONTRACT_VERSION
        }
        payload = {
          'record_kind' => 'incident',
          'incident' => incident,
          'payload_sha256' => Chartwebprem::RuntimePrimitives.sha256_hex(canonical_json(incident))
        }
        @repo.create_state(
          tenant_id: tenant_id,
          feature_id: FEATURE_ID,
          entity_key: ENTITY_KEY,
          payload: payload,
          actor_id: actor_id
        )
      end

      def validate_own19_tuple!(tenant_id:, subject:, relation:, object_type:, object_id:)
        fields = {
          'tenant_id' => tenant_id.to_s.strip,
          'subject' => subject.to_s.strip,
          'relation' => relation.to_s.strip,
          'object_type' => object_type.to_s.strip,
          'object_id' => object_id.to_s.strip
        }
        fields.each do |key, value|
          if value.empty?
            raise Chartwebprem::RuntimePrimitives::ValidationError, "OWN-19 schema violation: #{key} is required"
          end
          unless OWN19_TOKEN_PATTERN.match?(value)
            raise Chartwebprem::RuntimePrimitives::ValidationError, "OWN-19 schema violation: invalid #{key} format"
          end
        end
        fields
      end

      def build_policy_payload(tenant_id:, subject:, relation:, object_type:, object_id:)
        tuple = validate_own19_tuple!(
          tenant_id: tenant_id,
          subject: subject,
          relation: relation,
          object_type: object_type,
          object_id: object_id
        )
        {
          'record_kind' => 'policy',
          'schema' => 'OWN-19',
          'contract_version' => CONTRACT_VERSION,
          'tuple' => tuple,
          'payload_sha256' => Chartwebprem::RuntimePrimitives.sha256_hex(canonical_json(tuple)),
          'degraded_mode' => @degraded_registry.degraded?(tenant_id)
        }
      end

      def evaluate_graph(tenant_id:, target:)
        policies = @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: 1000)
                        .select { |r| policy_record?(r) && r[:status] == 'active' }
                        .map { |r| r[:payload]['tuple'] }
                        .compact

        by_subject = Hash.new { |h, k| h[k] = [] }
        policies.each { |tuple| by_subject[tuple['subject']] << tuple }

        queue = [[target['subject'], 0, [target['subject']]]]
        visited = Set.new([target['subject']])

        until queue.empty?
          current_subject, depth, path = queue.shift
          tuples = by_subject[current_subject]

          direct_hit = tuples.find do |t|
            t['relation'] == target['relation'] &&
              t['object_type'] == target['object_type'] &&
              t['object_id'] == target['object_id']
          end
          if direct_hit
            return {
              allowed: true,
              direct: depth.zero?,
              depth: depth,
              path: path + ["#{target['object_type']}:#{target['object_id']}"],
              reason: depth.zero? ? 'direct_tuple_match' : 'transitive_tuple_match'
            }
          end

          next if depth >= MAX_TRAVERSAL_DEPTH

          tuples.each do |t|
            next_refs = [
              "#{t['object_type']}:#{t['object_id']}",
              "#{t['object_type']}:#{t['object_id']}##{t['relation']}"
            ]
            next_refs.each do |ref|
              next if visited.include?(ref)

              visited.add(ref)
              queue << [ref, depth + 1, path + [ref]]
            end
          end
        end

        { allowed: false, direct: false, depth: 0, path: [], reason: 'no_matching_tuple' }
      end

      def policy_record?(record)
        payload = record[:payload]
        payload.is_a?(Hash) && payload['record_kind'] == 'policy'
      end

      def canonical_json(obj)
        JSON.generate(obj.sort.to_h)
      end

      def build_cloud_event(subject:, tenant_id:, data:)
        Chartwebprem::RuntimePrimitives.cloud_event(
          type: EVENT_TYPE,
          source: '/api/v2/chartwebprem/rebac_tenant_isolation',
          subject: subject,
          tenant_id: tenant_id,
          data: data.merge(contract_version: CONTRACT_VERSION, feature_id: FEATURE_ID)
        )
      end

      def build_envelope(record:, latency_ms:, action:)
        event = build_cloud_event(
          subject: record[:id],
          tenant_id: record[:tenant_id],
          data: { action: action, version: record[:version], entity_key: ENTITY_KEY }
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
