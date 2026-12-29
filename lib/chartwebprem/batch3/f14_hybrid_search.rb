class Chartwebprem::Batch3::F14HybridSearch
  include Chartwebprem::RuntimePrimitives
  FEATURE_ID = 'R21-F14'.freeze
  ENTITY_KEY = 'chartwebprem_search_sync_checkpoints_f14'.freeze
  EVENT_TYPE = 'com.meridian.r21.r24_hybrid_lexical_vector_search_adapter.v1'.freeze
  CONTRACT_VERSION = Chartwebprem::SearchProvider::CONTRACT
  CORPUS = Chartwebprem::SearchCorpus
  TRANSPORT = Chartwebprem::ContractTransport

  def initialize(repo:, tenant_id:, actor_id:)
    @repo = repo
    @actor = actor_id
    @tenant = tenant_id
    @scope = { tenant_id: tenant_id, feature_id: FEATURE_ID }
    @ranking = Chartwebprem::SearchRanking.new
  end

  def create_checkpoint(portal_id, key, after_id)
    payload = CORPUS.new(@tenant, portal_id).checkpoint(after_id)
    @repo.create_state(**@scope, actor_id: @actor, entity_key: ENTITY_KEY, payload: payload, idempotency_key: key)
  end

  def refresh(id, version)
    payload = find(id)[:payload]
    updated = CORPUS.new(@tenant, payload.fetch('portal_id')).checkpoint(payload.fetch('after_id'))
    @repo.update_state(**@scope, id: id, expected_version: version, payload: updated)
  end

  def find(id)
    @repo.find_state(**@scope, id: id)
  end

  def list
    @repo.list_states(**@scope, limit: 100)
  end

  def query(id, version, params)
    row = find(id)
    raise ConflictError unless row[:version] == version

    snapshot = row.fetch(:payload)
    top = params.fetch('top_k', 5)
    raise ValidationError unless top.is_a?(Integer) && top.between?(1, 20)

    ids, mode = rank(snapshot, params)
    results = present(row, ids, mode).first(top)
    envelope(row, results, mode)
  end

  private

  def rank(snapshot, params)
    text = params.fetch('query')
    vector = @ranking.quantize_int8(params['query_vector']) if params.key?('query_vector')
    corpus = CORPUS.new(@tenant, snapshot.fetch('portal_id'))
    ids = corpus.eligible(snapshot)
    return [[], 'stale'] if ids.empty?
    return local(corpus, ids, text) unless corpus.remote_enabled? && !degraded?

    [Chartwebprem::SearchProvider.new(@tenant, snapshot, ids).query(text, vector), 'hybrid_rrf']
  rescue TRANSPORT::Unavailable, TRANSPORT::Rejected
    local(corpus, ids, text)
  end

  def degraded?
    Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new.degraded?(@tenant)
  end

  def local(corpus, ids, text)
    [@ranking.lexical(corpus.documents(ids), text), 'degraded_bm25_only']
  end

  def present(row, ids, mode)
    ActiveRecord::Base.uncached do
      raise ConflictError unless find(row[:id])[:version] == row[:version]

      corpus = CORPUS.new(@tenant, row.dig(:payload, 'portal_id'))
      raise ConflictError if mode == 'hybrid_rrf' && !corpus.remote_enabled?

      corpus.present(ids, row[:payload])
    end
  end

  def envelope(row, results, mode)
    data = { mode: mode, result_count: results.size, contract: CONTRACT_VERSION }
    event = Chartwebprem::RuntimePrimitives.cloud_event(type: EVENT_TYPE, source: '/api/v2/chartwebprem/hybrid-search', subject: row[:id],
                                                        tenant_id: @tenant, data: data)
    data.merge(results: results, event: event)
  end
end
