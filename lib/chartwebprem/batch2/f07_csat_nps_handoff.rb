class Chartwebprem::Batch2::F07CsatNpsHandoff
  include Chartwebprem::RuntimePrimitives
  FEATURE_ID = 'R21-F07'.freeze
  ENTITY_KEY = 'chartwebprem_core_f07_state_f07'.freeze
  EVENT_TYPE = 'com.meridian.r21.csat_nps_handoff_to_r22_surveys.v1'.freeze
  DEFAULT_TARGET = 'r22_surveys_primary'.freeze
  DEFAULT_BASE_BACKOFF_MS = 250
  DEFAULT_MAX_BACKOFF_MS = 30_000
  VALID_SURVEY_TYPES = %w[csat nps].freeze
  MAX_COMMENT_LENGTH = 2000

  def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil)
    @repo = repo
    @circuit_breaker = circuit_breaker || TenantCircuitBreaker.new
    @degraded_registry = degraded_registry || TenantDegradedRegistry.new
    @rate_limiter = rate_limiter || TenantRateLimiter.new
  end

  def create_handoff(tenant_id:, actor_id:, survey_type:, score:, **options)
    conversation_id = options.fetch(:conversation_id)
    @repo.check_actor!(tenant_id, actor_id)
    guard_rate_limit!(tenant_id)
    type = normalize_survey_type!(survey_type)
    secret = options[:signing_secret] || Chartwebprem::CompositionRoot.signing_secret!
    fields = { 'survey_type' => type, 'score' => normalize_score!(type, score), 'conversation_id' => conversation_id.to_s,
               'target' => options.fetch(:target, DEFAULT_TARGET), 'comment' => normalize_comment!(options[:comment]) }
    raise ValidationError if fields['conversation_id'].blank? || fields['target'].blank?

    record = persist(tenant_id, actor_id, fields, options[:idempotency_key], secret)
    { feature_id: FEATURE_ID, record: record, event: cloud_event(record) }
  end

  def get_handoff(tenant_id:, id:)
    guard_rate_limit!(tenant_id)
    row = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
    raise NotFoundError unless row[:entity_key] == ENTITY_KEY

    verify!(row)
  end

  def update_handoff(tenant_id:, actor_id:, id:, expected_version:, score:)
    @repo.check_actor!(tenant_id, actor_id)
    data = get_handoff(tenant_id: tenant_id, id: id).fetch(:payload)
    data['score'] = normalize_score!(data['survey_type'], score)
    row = @repo.update_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id, expected_version: expected_version,
                             payload: sign(data, Chartwebprem::CompositionRoot.signing_secret!))
    { record: row, event: cloud_event(row) }
  end

  def delete_handoff(tenant_id:, id:)
    row = get_handoff(tenant_id: tenant_id, id: id)
    @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id, expected_version: row[:version])
    { deleted: true, id: id }
  end

  def progress_stream(tenant_id:, id:)
    row = get_handoff(tenant_id: tenant_id, id: id)
    data = row[:payload].slice('status', 'state_checksum').merge('handoff_id' => id)
    %w[transition status].map.with_index do |stage, index|
      Chartwebprem::RuntimePrimitives.format_sse(event: "handoff.#{stage}", id: "#{id}-#{row[:version]}-#{index}", data: data)
    end.join
  end

  def circuit_breaker_key(tenant_id, target)
    "r22-surveys:#{tenant_id}:#{target}"
  end

  def total_usage(tenant_id:)
    @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
  end

  def compute_backoff_schedule(**)
    self.class.backoff(**)
  end

  def self.backoff(attempt:, base_ms: DEFAULT_BASE_BACKOFF_MS, max_ms: DEFAULT_MAX_BACKOFF_MS, seed: FEATURE_ID)
    att = attempt.to_i
    base = base_ms.to_i
    max = max_ms.to_i
    raise ArgumentError, 'attempt must be >= 1' if att < 1
    raise ArgumentError, 'base_ms must be > 0' if base <= 0
    raise ArgumentError, 'max_ms must be >= base_ms' if max < base

    exponent = [att - 1, 30].min
    exponential_ms = [base * (2**exponent), max].min
    digest = Chartwebprem::RuntimePrimitives.sha256_hex("#{seed}:#{att}:#{base}:#{max}")
    jitter_ratio = digest[0, 8].to_i(16) / 4_294_967_296.0
    half = exponential_ms * 0.5
    delay_ms = [(half + (half * jitter_ratio)).round, max].min

    {
      attempt: att, base_ms: base, max_ms: max,
      exponential_ms: exponential_ms,
      jitter_ratio: jitter_ratio.round(6),
      delay_ms: delay_ms,
      algorithm: 'sha256_deterministic_exponential_jitter'
    }
  end

  private

  def persist(tenant, actor, fields, key, secret)
    fingerprint = Chartwebprem::RuntimePrimitives.hmac_sha256(secret, [tenant.to_s, actor, fields.sort].to_json)
    prior = @repo.replay_for(key, fingerprint)
    return verify!(prior) if prior

    data = fields.merge('request_digest' => fingerprint).merge(delivery_state(tenant, fields['target']))
    @repo.create_state(tenant_id: tenant, actor_id: actor, feature_id: FEATURE_ID, entity_key: ENTITY_KEY,
                       payload: sign(data, secret), idempotency_key: key)
  end

  def delivery_state(tenant, target)
    reason = if @degraded_registry.degraded?(tenant)
               'tenant_degraded_mode'
             elsif @circuit_breaker.open?(circuit_breaker_key(tenant, target))
               'target_circuit_open'
             end
    return { 'degraded_mode' => false, 'status' => 'queued' } unless reason

    { 'degraded_mode' => true, 'status' => 'degraded_fallback', 'fallback_reason' => reason,
      'backoff_schedule' => compute_backoff_schedule(attempt: 1).stringify_keys }
  end

  def sign(data, secret)
    payload = data.except('state_checksum', 'state_hmac')
    payload['backoff_schedule'] = payload['backoff_schedule'].sort.to_h if payload['backoff_schedule']
    digest = Chartwebprem::RuntimePrimitives.sha256_hex(payload.sort)
    payload.merge('state_checksum' => digest, 'state_hmac' => Chartwebprem::RuntimePrimitives.hmac_sha256(secret, digest))
  end

  def verify!(row)
    raise ConflictError unless sign(row[:payload], Chartwebprem::CompositionRoot.signing_secret!) == row[:payload]

    row
  end

  def cloud_event(row)
    Chartwebprem::RuntimePrimitives.cloud_event(type: EVENT_TYPE, source: '/api/v2/chartwebprem/csat-nps', subject: row[:id],
                                                tenant_id: row[:tenant_id], data: row[:payload].slice('survey_type', 'status', 'state_checksum'))
  end

  def guard_rate_limit!(tenant_id)
    raise Chartwebprem::RuntimePrimitives::RateLimitError, 'Rate limit exceeded' unless @rate_limiter.allow?(tenant_id)
  end

  def normalize_survey_type!(survey_type)
    normalized = survey_type.to_s.strip.downcase
    return normalized if VALID_SURVEY_TYPES.include?(normalized)

    raise ArgumentError, "Invalid survey_type: #{survey_type.inspect}. Expected one of: #{VALID_SURVEY_TYPES.join(', ')}"
  end

  def normalize_score!(survey_type, score)
    raise ArgumentError, 'score must be an Integer' unless score.is_a?(Integer)

    case survey_type
    when 'csat'
      raise ArgumentError, 'CSAT score must be between 1 and 5' unless (1..5).cover?(score)
    when 'nps'
      raise ArgumentError, 'NPS score must be between 0 and 10' unless (0..10).cover?(score)
    else
      raise ArgumentError, "Unsupported survey_type: #{survey_type}"
    end
    score
  end

  def normalize_comment!(comment)
    return nil if comment.nil?

    text = comment.to_s.strip
    raise ArgumentError, "comment exceeds maximum length of #{MAX_COMMENT_LENGTH}" if text.length > MAX_COMMENT_LENGTH

    text
  end
end
