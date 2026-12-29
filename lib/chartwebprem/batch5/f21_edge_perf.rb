class Chartwebprem::Batch5::F21EdgePerf
  include Chartwebprem::RuntimePrimitives
  FEATURE_ID = 'R21-F21'.freeze
  ENTITY_KEY = 'chartwebprem_perf_benchmark_runs_f21'.freeze
  EVENT_TYPE = 'com.meridian.r21.edge_caching_streaming_latency_optimization.v1'.freeze
  CONTRACT = 'internal.core.v1'.freeze
  SAMPLES = 20
  MAX_BYTES = 16.kilobytes

  def initialize(repo:, account:, user:)
    @repo = repo
    @account = account
    @actor = user.id
    @scope = { tenant_id: account.id, feature_id: FEATURE_ID }
  end

  def dashboard
    authorize!
    choices = published.order(updated_at: :desc).limit(50).map do |article|
      { id: article.id, title: article.title, locale: article.locale, version: Chartwebprem::PublicArticleCache.new(article).version }
    end
    { articles: choices, items: @repo.list_states(**@scope, limit: 20), contract: CONTRACT, disabled: disabled? }
  end

  def find(id)
    @repo.find_state(**@scope, id: id)
  end

  def run(id, version, key)
    authorize!
    raise ValidationError unless id.is_a?(Integer) && id.between?(1, (2**63) - 1) && version.is_a?(String) && version.match?(/\A[a-f0-9]{64}\z/)
    raise CircuitOpenError if disabled?

    fingerprint = Digest::SHA256.hexdigest([CONTRACT, id, version].to_json)
    article = published.find_by(id: id)
    raise NotFoundError unless article

    article.with_lock { record(article, version, key, fingerprint) }
  end

  def stream(cursor)
    raise ValidationError unless cursor.match?(/\A\d{1,18}\z/)

    @repo.changes_after(cursor.to_i).map do |row|
      event = Chartwebprem::RuntimePrimitives.cloud_event(type: EVENT_TYPE, source: '/api/v2/chartwebprem/edge-perf',
                                                          subject: row.payload.fetch('id'), tenant_id: @account.id, data: row.payload)
      event['id'] = "edge-#{row.id}"
      event['time'] = row.created_at.utc.iso8601
      Chartwebprem::RuntimePrimitives.format_sse(event: 'benchmark.created', data: event, id: row.sequence.to_s)
    end
  end

  private

  def authorize!
    @repo.check_actor!(@account.id, @actor)
  end

  def disabled?
    ENV.fetch('CHARTWEBPREM_ARTICLE_CACHE', 'true') != 'true' || TenantDegradedRegistry.new.degraded?(@account.id)
  end

  def published
    Article.published.joins(:portal).where(account_id: @account.id, portals: { account_id: @account.id, archived: false })
           .where('octet_length(articles.content) <= ?', MAX_BYTES)
  end

  def record(article, version, key, fingerprint)
    raise NotFoundError unless published.exists?(id: article.id)

    cache = Chartwebprem::PublicArticleCache.new(article)
    raise ConflictError unless cache.version == version

    prior = @repo.replay_for(key, fingerprint)
    return prior if prior

    payload = measure(cache).merge('article_id' => article.id, 'locale' => article.locale, 'version' => version,
                                   'contract' => CONTRACT, 'request_digest' => fingerprint)
    @repo.create_state(**@scope, actor_id: @actor, entity_key: ENTITY_KEY, idempotency_key: key, payload: payload)
  end

  def measure(cache)
    sample = cache.fetch
    raise CircuitOpenError if sample.source == 'bypass'

    baseline = []
    optimized = []
    started = monotonic
    SAMPLES.times do
      baseline << duration(sample.html) { cache.render }
      optimized << duration(sample.html) { cache.fetch.html }
      raise CircuitOpenError if monotonic - started > 2
    end
    report(baseline, optimized)
  end

  def monotonic
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  def duration(expected)
    start = monotonic
    value = yield
    elapsed = monotonic - start
    raise ConflictError unless value == expected

    (elapsed * 1_000_000).round(3)
  end

  def report(baseline, optimized)
    index = (SAMPLES * 0.95).ceil - 1
    before = baseline.sort[index]
    after = optimized.sort[index]
    raise CircuitOpenError unless before.positive?

    reduction = (1 - (after / before)) * 100
    { 'baseline_us' => baseline, 'cached_us' => optimized, 'samples' => SAMPLES, 'p95_baseline_us' => before,
      'p95_cached_us' => after, 'reduction_pct' => reduction.round(2), 'met_target' => reduction >= 40 }
  end
end
