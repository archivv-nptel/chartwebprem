# frozen_string_literal: true

class Chartwebprem::Batch1::F05CrmSidebar
  include Chartwebprem::Batch1::CrmRules
  include Chartwebprem::Batch1::CrmFields

  RuntimePrimitives = Chartwebprem::RuntimePrimitives
  AuthGuard = Chartwebprem::AuthGuard
  FEATURE_ID = 'R21-F05'
  ENTITY_KEY = 'chartwebprem_core_f05_state_f05'
  CLOUD_EVENT_TYPE = 'com.meridian.r21.r26_crm_account_context_sidebar.v1'
  CLOUD_EVENT_SOURCE = '/api/v2/chartwebprem/crm_sidebar'
  SLA_CACHED_MS = 12
  SLA_COLD_MS = 45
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

  def create_profile(tenant_id:, actor_id:, account_ref:, **params)
    fields = params.fetch(:fields, {})
    rules = params.fetch(:rules, {})
    idempotency_key = params[:idempotency_key]
    check_resilience!(tenant_id)
    ref = validate_account_ref!(account_ref)
    normalized_rules = validate_rules!(rules)
    @repo.check_actor!(tenant_id, actor_id)
    fingerprint = RuntimePrimitives.hmac_sha256(signing_secret!, canonical_json([tenant_id.to_s, actor_id, ref, fields, normalized_rules]))
    previous = @repo.replay_for(idempotency_key, fingerprint)
    return format_result(previous, tenant_id, 'create_profile') if previous && verify_record_digest!(previous)

    payload = build_signed_payload(ref, fields, normalized_rules, fingerprint)
    record = persist_created_state(tenant_id, actor_id, payload, idempotency_key)
    format_result(record, tenant_id, 'create_profile')
  end

  def get_profile(tenant_id:, id:, decrypt_sensitive: false)
    check_resilience!(tenant_id)
    record = fetch_verified_state!(tenant_id, id)
    format_profile(record, decrypt_sensitive: decrypt_sensitive)
  end

  def list_profiles(tenant_id:, limit: 50)
    check_resilience!(tenant_id)
    rows = @repo.list_states(tenant_id: tenant_id.to_s, feature_id: FEATURE_ID, limit: limit.to_i, filter: { 'rules' => {} })
    rows = rows.select { |row| row[:entity_key] == ENTITY_KEY }
    rows.each { |row| verify_record_digest!(row) }
    { profiles: rows.map { |row| format_profile(row) }, sla: sla_metadata }
  end

  def update_profile(tenant_id:, actor_id:, id:, expected_version:, **params)
    @repo.check_actor!(tenant_id, actor_id)
    fields, rules, status = params.values_at(:fields, :rules, :status)
    check_resilience!(tenant_id)
    current = fetch_verified_state!(tenant_id, id)
    payload = merge_signed_payload(current[:payload], fields, rules)
    updated = @repo.update_state(
      tenant_id: tenant_id.to_s, feature_id: FEATURE_ID, id: id.to_s,
      expected_version: expected_version.to_i, payload: payload, status: status
    )
    format_result(updated, tenant_id, 'update_profile')
  end

  def delete_profile(tenant_id:, actor_id:, id:)
    @repo.check_actor!(tenant_id, actor_id)
    check_resilience!(tenant_id)
    fetch_verified_state!(tenant_id, id)
    @repo.delete_state(tenant_id: tenant_id.to_s, feature_id: FEATURE_ID, id: id.to_s)
    {
      deleted: true,
      id: id.to_s,
      usage_total: @repo.total_usage(tenant_id: tenant_id.to_s, feature_id: FEATURE_ID),
      cloud_event: build_cloud_event(tenant_id, id.to_s, { op: 'delete_profile' }),
      sla: sla_metadata
    }
  end

  def authorize_context(tenant_id:, actor_id:, id:, account_ref:, context:)
    @repo.check_actor!(tenant_id, actor_id)
    profile = get_profile(tenant_id: tenant_id, id: id)
    raise RuntimePrimitives::ForbiddenError unless profile[:account_ref] == account_ref && profile[:status] == 'active'

    result = run_dag_evaluation(validate_rules!(profile.fetch(:rules)), context)
    raise RuntimePrimitives::ForbiddenError unless result[:decision] == 'allow'

    result
  end

  def evaluate_rules(tenant_id:, actor_id:, id:, context: {})
    check_resilience!(tenant_id)
    record = fetch_verified_state!(tenant_id, id)
    rules = validate_rules!(record[:payload]['rules'] || {})
    evaluation = run_dag_evaluation(rules, context)
    @repo.create_state(tenant_id: tenant_id, actor_id: actor_id, feature_id: FEATURE_ID, entity_key: 'rule-check',
                       payload: { 'checked' => id, 'decision' => evaluation[:decision] }, idempotency_key: nil)
    evaluation.merge(
      profile_id: record[:id],
      digest_verified: true,
      cloud_event: build_cloud_event(tenant_id, record[:id], { op: 'evaluate_rules', decision: evaluation[:decision] }),
      sla: sla_metadata
    )
  end

  def verify_audit_chain(tenant_id:)
    check_resilience!(tenant_id)
    @repo.audit_status(tenant_id, FEATURE_ID)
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

  def fetch_verified_state!(tenant_id, id)
    record = @repo.find_state(tenant_id: tenant_id.to_s, feature_id: FEATURE_ID, id: id.to_s)
    raise RuntimePrimitives::NotFoundError unless record[:entity_key] == ENTITY_KEY

    verify_record_digest!(record)
    record
  end

  def persist_created_state(tenant_id, actor_id, payload, idempotency_key)
    @repo.create_state(
      tenant_id: tenant_id.to_s, feature_id: FEATURE_ID, entity_key: ENTITY_KEY,
      payload: payload, actor_id: actor_id.to_s, idempotency_key: idempotency_key
    )
  end

  def format_result(record, tenant_id, operation)
    {
      profile: format_profile(record), replayed: record.fetch(:replayed, false),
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
end
