# Local administrator policy previews cannot grant live R22 access.
class Chartwebprem::Batch2::F09RebacTenantIsolation
  include Chartwebprem::RuntimePrimitives
  FEATURE_ID = 'R21-F09'.freeze
  ENTITY_KEY = 'chartwebprem_reliability_incidents_f09'.freeze
  EVENT_TYPE = 'com.meridian.r21.r22_authzed_rebac_tenant_isolation.v1'.freeze
  CONTRACT_VERSION = 'contracts.auth.rebac.grpc.v1'.freeze
  FIELDS = %w[subject relation object_type object_id].freeze
  TOKEN = %r{\A[a-zA-Z0-9][a-zA-Z0-9._:#/-]{0,127}\z}

  def initialize(repo:, actor_id:, circuit_breaker: nil, rate_limiter: nil)
    @repo = repo
    @actor = actor_id
    @breaker = circuit_breaker || TenantCircuitBreaker.new
    @limiter = rate_limiter || TenantRateLimiter.new
  end

  def create_policy(tenant_id:, actor_id:, idempotency_key: nil, requested_tenant_id: nil, **fields)
    guard!(tenant_id, requested_tenant_id, actor_id)
    row = @repo.create_state(tenant_id: tenant_id, actor_id: @actor, feature_id: FEATURE_ID, entity_key: ENTITY_KEY,
                             payload: policy(tenant_id, fields), idempotency_key: idempotency_key)
    envelope(row, 'policy_created')
  end

  def get_policy(tenant_id:, id:, requested_tenant_id: nil)
    guard!(tenant_id, requested_tenant_id)
    row = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
    verify!(row)
  end

  def list_policies(tenant_id:, limit: 50)
    guard!(tenant_id)
    rows = @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit, filter: { 'record_kind' => 'policy' })
    rows.each { |row| verify!(row) }
  end

  def update_policy(tenant_id:, actor_id:, id:, expected_version:, **fields)
    @repo.check_actor!(tenant_id, actor_id)
    get_policy(tenant_id: tenant_id, id: id)
    row = @repo.update_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id,
                             expected_version: expected_version, payload: policy(tenant_id, fields))
    envelope(row, 'policy_updated')
  end

  def delete_policy(tenant_id:, id:, expected_version: nil)
    row = get_policy(tenant_id: tenant_id, id: id)
    @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id, expected_version: expected_version || row[:version])
    { deleted: true, id: id }
  end

  def check_permission(tenant_id:, requested_tenant_id: nil, **fields)
    guard!(tenant_id)
    if requested_tenant_id && requested_tenant_id.to_s != tenant_id.to_s
      return { allowed: false, reason: 'cross_tenant_idor_denied', incident_id: incident(tenant_id, requested_tenant_id) }
    end

    tuple = policy(tenant_id, fields).fetch('tuple')
    rows = list_policies(tenant_id: tenant_id, limit: 100)
    Chartwebprem::RebacPreview.new(rows).check(tuple)
  end

  def replay_outbox(tenant_id:)
    guard!(tenant_id)
    rows = @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: 100)
    items = rows.map do |row|
      payload = row.fetch(:payload)
      digest = checksum(payload['tuple'] || payload['incident'] || payload['invalidation'] || {})
      { id: row[:id], version: row[:version], checksum_valid: payload['payload_sha256'] == digest, payload_sha256: digest }
    end
    valid = items.count { |item| item[:checksum_valid] }
    { replayed_count: items.size, valid_count: valid, corrupted_count: items.size - valid, items: items }
  end

  def total_usage(tenant_id:)
    @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
  end

  private

  def guard!(tenant, requested = nil, actor = @actor)
    raise RateLimitError unless @limiter.allow?(tenant)
    raise CircuitOpenError if @breaker.open?(tenant)

    @repo.check_actor!(tenant, actor)
    return if requested.nil? || requested.to_s == tenant.to_s

    incident(tenant, requested)
    raise ForbiddenError
  end

  def incident(tenant, requested)
    value = requested.to_s
    raise ValidationError unless TOKEN.match?(value)

    data = { 'tenant_id' => tenant.to_s, 'actor_id' => @actor.to_s, 'requested_tenant_id' => value, 'reason' => 'cross_tenant_idor_denied' }
    payload = { 'record_kind' => 'incident', 'incident' => data, 'payload_sha256' => checksum(data) }
    @repo.create_state(tenant_id: tenant, actor_id: @actor, feature_id: FEATURE_ID, entity_key: ENTITY_KEY, idempotency_key: nil,
                       payload: payload)[:id]
  end

  def policy(tenant, fields)
    attrs = fields.stringify_keys
    raise ValidationError, 'Invalid OWN-19 tuple' unless attrs.keys.sort == FIELDS.sort && attrs.values.all? do |v|
      v.is_a?(String) && TOKEN.match?(v)
    end

    tuple = attrs.merge('tenant_id' => tenant.to_s)
    { 'record_kind' => 'policy', 'tuple' => tuple, 'schema' => 'OWN-19', 'contract_version' => CONTRACT_VERSION, 'payload_sha256' => checksum(tuple) }
  end

  def checksum(data)
    Chartwebprem::RuntimePrimitives.sha256_hex(data.sort.to_h)
  end

  def verify!(row)
    data = row.fetch(:payload)
    raise NotFoundError unless data['record_kind'] == 'policy'
    raise ConflictError unless data['tuple'].is_a?(Hash) && checksum(data['tuple']) == data['payload_sha256']

    row
  end

  def envelope(row, action)
    event = Chartwebprem::RuntimePrimitives.cloud_event(type: EVENT_TYPE, tenant_id: row[:tenant_id], subject: row[:id],
                                                        source: '/api/v2/chartwebprem/rebac-tenant-isolation',
                                                        data: { action: action, version: row[:version] })
    { feature_id: FEATURE_ID, entity_key: ENTITY_KEY, contract_version: CONTRACT_VERSION, record: row, event: event, replayed: row[:replayed] }
  end
end
