class Chartwebprem::SearchProvider
  TRANSPORT = Chartwebprem::ContractTransport
  CONTRACT = 'contracts.search.hybrid.http.v1'.freeze

  def initialize(tenant, snapshot, ids)
    @tenant = tenant.to_s
    @snapshot = snapshot
    @ids = ids
  end

  def query(text, vector)
    client = TRANSPORT.new('R24_SEARCH', timeout: 0.15)
    filters = { tenant_id: @tenant, portal_id: @snapshot['portal_id'], article_ids: @ids,
                revisions: @snapshot.fetch('versions').slice(*@ids.map(&:to_s)) }
    request = { contract: CONTRACT, query: text, vector: vector, quantization: 'int8', lexical: 'bm25', ann: true, filter: filters }
    response = client.post(request.to_json, headers)
    validate(response)
    Chartwebprem::SearchRanking.new.fuse(response['bm25'], response['ann'])
  end

  private

  def headers
    secret = ENV.fetch('CHARTWEBPREM_R24_SEARCH_SIGNING_KEY', '')
    raise TRANSPORT::Unavailable if secret.bytesize < 32

    now = Time.current.to_i
    claims = { iss: 'R21', aud: 'R24', sub: @tenant, portal_id: @snapshot['portal_id'], iat: now, exp: now + 30,
               scope: 'search', filter_digest: Digest::SHA256.hexdigest(@ids.to_json) }
    { 'Authorization' => "Bearer #{JWT.encode(claims, secret, 'HS256')}", 'X-Contract-Version' => CONTRACT }
  end

  def validate(response)
    raise TRANSPORT::Rejected unless response.is_a?(Hash) && response.keys.sort == %w[ann bm25 contract portal_id tenant_id]
    raise TRANSPORT::Rejected unless response['contract'] == CONTRACT && response['tenant_id'] == @tenant
    raise TRANSPORT::Rejected unless response['portal_id'].eql?(@snapshot['portal_id'])

    validate_rankings(response)
  end

  def validate_rankings(response)
    %w[bm25 ann].each do |key|
      ids = response.fetch(key)
      raise TRANSPORT::Rejected unless ids.is_a?(Array) && ids == ids.uniq && (ids - @ids).empty?
    end
  end
end
