class Chartwebprem::Batch3::F15CiQualitySuite
  include Chartwebprem::RuntimePrimitives
  FEATURE_ID = 'R21-F15'.freeze
  ENTITY_KEY = 'chartwebprem_ci_quality_snapshots_f15'.freeze
  EVENT_TYPE = 'com.meridian.r21.automated_contract_load_regression_ci_suite.v1'.freeze
  DEFAULT_MAX_P95_LATENCY_MS = 250.0
  CONTRACT = Chartwebprem::QualityContract

  def self.measure(samples)
    raise ValidationError unless samples.is_a?(Array) && samples.size.between?(20, 1000)
    raise ValidationError unless samples.all? { |time| time.is_a?(Numeric) && time.finite? && time >= 0 }

    p95 = samples.sort[(samples.length * 0.95).ceil - 1]
    { 'samples' => samples.length, 'p95_ms' => p95, 'limit_ms' => DEFAULT_MAX_P95_LATENCY_MS, 'within_budget' => p95 < DEFAULT_MAX_P95_LATENCY_MS }
  end

  def initialize(repo:, actor_id:, tenant_id:)
    @repo = repo
    @actor = actor_id
    @scope = { tenant_id: tenant_id, feature_id: FEATURE_ID }
  end

  def list
    @repo.list_states(**@scope, limit: 50)
  end

  def find(id)
    @repo.find_state(**@scope, id: id)
  end

  def create_snapshot(schema, key)
    payload = evaluate(schema)
    row = @repo.create_state(**@scope, actor_id: @actor, entity_key: ENTITY_KEY, payload: payload, idempotency_key: key)
    envelope(row)
  end

  def replace(id, version, schema)
    payload = evaluate(schema)
    row = @repo.update_state(**@scope, id: id, expected_version: version, payload: payload)
    envelope(row)
  end

  def evaluate(schema)
    changes = CONTRACT.new.compare(schema)
    degraded = Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new.degraded?(@scope.fetch(:tenant_id))
    { 'schema_sha256' => fingerprint(schema), 'contract' => 'bulk_actions.v1', 'changes' => changes, 'degraded' => degraded,
      'compatible' => changes.empty? && !degraded }
  end

  private

  def fingerprint(schema)
    Digest::SHA256.hexdigest(canonical(schema).to_json)
  end

  def canonical(value)
    case value
    when Hash then value.sort.to_h.transform_values { |v| canonical(v) }
    when Array then value.map { |v| canonical(v) }
    else value
    end
  end

  def envelope(row)
    data = row.fetch(:payload).except('changes')
    event = Chartwebprem::RuntimePrimitives.cloud_event(type: EVENT_TYPE, source: '/api/v2/chartwebprem/ci-quality-suite', subject: row[:id],
                                                        tenant_id: @scope[:tenant_id], data: data)
    event['id'] = "#{row[:id]}-#{row[:version]}"
    event['time'] = row[:updated_at].utc.iso8601
    row.merge(event: event)
  end
end
