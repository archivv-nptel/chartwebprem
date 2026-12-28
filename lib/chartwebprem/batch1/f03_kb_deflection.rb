# frozen_string_literal: true

# R21-F03: R42 Knowledge-Base Autonomous Deflection service.
# Implements conflict-free delta reconciliation (Lamport + vector clocks with SHA-256 tie-break),
# deterministic snapshot compaction, and grounded TF/token-overlap query deflection.
class Chartwebprem::Batch1::F03KbDeflection
  include Chartwebprem::Batch1::ArticleSnapshot
  include Chartwebprem::Batch1::ArticleReconciliation
  include Chartwebprem::Batch1::CitationRanking

  RuntimePrimitives = Chartwebprem::RuntimePrimitives
  FEATURE_ID = 'R21-F03'
  ENTITY_KEY = 'chartwebprem_core_f03_state_f03'
  EVENT_TYPE = 'com.meridian.r21.r42_knowledge_base_autonomous_deflection.v1'
  EVENT_SOURCE = '/chartwebprem/r21/f03'
  SLA_P95_MS = 45
  DEFAULT_MIN_CONFIDENCE = 0.35
  STOP_WORDS = %w[the a an is are was were to of in for on with at by from as or and be this that it].freeze

  def initialize(repository:, signing_secret_provider:, circuit_breaker: nil, rate_limiter: nil,
                 degraded_registry: nil)
    @repo = repository
    @signing_secret_provider = signing_secret_provider
    @circuit_breaker = circuit_breaker || RuntimePrimitives::TenantCircuitBreaker.new
    @rate_limiter = rate_limiter || RuntimePrimitives::TenantRateLimiter.new
    @degraded_registry = degraded_registry || RuntimePrimitives::TenantDegradedRegistry.new
  end

  def create_article(tenant_id:, actor_id:, title:, body:, **options)
    guard_tenant!(tenant_id)
    content = validated_content!(title: title, body: body, tags: options.fetch(:tags, []), rules: options.fetch(:rules, []))
    payload = initial_payload(content, options.fetch(:node_id, 'primary'))
    record = @repo.create_state(
      tenant_id: tenant_id, feature_id: FEATURE_ID, entity_key: ENTITY_KEY,
      payload: payload, actor_id: actor_id, idempotency_key: options[:idempotency_key]
    )
    @circuit_breaker.record_success(tenant_id)
    { article: record, event: build_event(tenant_id, record[:id], 'created', record[:version]) }
  end

  def get_article(tenant_id:, id:)
    guard_tenant!(tenant_id)
    fetch_article!(tenant_id, id)
  end

  def list_articles(tenant_id:, limit: 50)
    guard_tenant!(tenant_id)
    rows = @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit.to_i)
    { articles: rows, total: rows.length, sla_p95_ms: SLA_P95_MS }
  end

  def update_article(tenant_id:, actor_id:, id:, expected_version:, **attrs)
    current = fetch_article!(tenant_id, id)
    delta = build_causal_delta(current[:payload], attrs)
    reconcile_delta(
      tenant_id: tenant_id, actor_id: actor_id, id: id,
      expected_version: expected_version, delta: delta
    )
  end

  def reconcile_delta(tenant_id:, actor_id:, id:, expected_version:, delta:)
    @repo.check_actor!(tenant_id, actor_id)
    guard_tenant!(tenant_id)
    current = fetch_article!(tenant_id, id)
    merged, outcome = merge_payload(current[:payload], delta)
    return { article: current, merge_outcome: outcome } if outcome == 'duplicate'

    updated = @repo.update_state(
      tenant_id: tenant_id, feature_id: FEATURE_ID, id: id,
      expected_version: expected_version, payload: merged
    )
    @circuit_breaker.record_success(tenant_id)
    { article: updated, merge_outcome: outcome, event: build_event(tenant_id, id, outcome, updated[:version]) }
  end

  def compact_snapshot(tenant_id:, actor_id:, id:, expected_version:)
    @repo.check_actor!(tenant_id, actor_id)
    guard_tenant!(tenant_id)
    current = fetch_article!(tenant_id, id)
    compacted, pruned = build_compacted_payload(current[:payload])
    updated = @repo.update_state(
      tenant_id: tenant_id, feature_id: FEATURE_ID, id: id,
      expected_version: expected_version, payload: compacted
    )
    @circuit_breaker.record_success(tenant_id)
    {
      article: updated, pruned_deltas: pruned, snapshot_digest: compacted['snapshot_digest'],
      event: build_event(tenant_id, id, 'compacted', updated[:version])
    }
  end

  def deflect_query(tenant_id:, actor_id:, query:, min_confidence: DEFAULT_MIN_CONFIDENCE, limit: 50)
    @repo.check_actor!(tenant_id, actor_id)
    guard_tenant!(tenant_id)
    q_tokens = tokenize_query!(query)
    threshold = validated_threshold!(min_confidence)
    articles = @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit.to_i)
    articles = yield(articles) if block_given?
    best = score_articles(articles, q_tokens).select { |row| row[:citations].any? }.max_by { |c| [c[:score], c[:article_id]] }
    result = build_deflection_result(best, threshold)
    @circuit_breaker.record_success(tenant_id)
    result.merge(event: build_event(tenant_id, result[:decision], 'deflected', 1))
  rescue RuntimePrimitives::CircuitOpenError
    build_deflection_result(nil, DEFAULT_MIN_CONFIDENCE).merge(fallback_used: true)
  end

  def delete_article(tenant_id:, actor_id:, id:)
    @repo.check_actor!(tenant_id, actor_id)
    guard_tenant!(tenant_id)
    deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
    raise RuntimePrimitives::NotFoundError, "Article #{id} not found" unless deleted

    @circuit_breaker.record_success(tenant_id)
    {
      deleted: true, id: id.to_s,
      total_usage: @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID),
      event: build_event(tenant_id, id, 'deleted', 0)
    }
  end

  private

  def guard_tenant!(tenant_id)
    key = tenant_id.to_s
    raise RuntimePrimitives::ValidationError, 'tenant_id is required' if key.strip.empty?
    raise RuntimePrimitives::CircuitOpenError, "Circuit open for tenant #{key}" if @circuit_breaker.open?(key)
    raise RuntimePrimitives::RateLimitError, "Rate limit exceeded for tenant #{key}" unless @rate_limiter.allow?(key)
    raise RuntimePrimitives::CircuitOpenError, "Tenant #{key} in degraded mode" if @degraded_registry.degraded?(key)
  end

  def fetch_article!(tenant_id, id)
    record = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
    raise RuntimePrimitives::NotFoundError, "Article #{id} not found" unless record

    record
  end

  def validated_content!(title:, body:, tags:, rules:)
    t = title.to_s.strip
    b = body.to_s.strip
    raise RuntimePrimitives::ValidationError, 'title and body are required' if t.empty? || b.empty?

    {
      'title' => t,
      'body' => b,
      'tags' => Array(tags).map { |x| x.to_s.strip.downcase }.reject(&:empty?).uniq.sort,
      'rules' => Array(rules).map { |x| x.to_s.strip }.reject(&:empty?).uniq.sort
    }
  end

  def build_event(tenant_id, subject, action, version)
    RuntimePrimitives.cloud_event(
      type: EVENT_TYPE, source: EVENT_SOURCE, subject: subject, tenant_id: tenant_id,
      data: { feature_id: FEATURE_ID, action: action, version: version, entity_key: ENTITY_KEY }
    )
  end
end
