# frozen_string_literal: true

require 'net/http'

class Chartwebprem::R42Context
  include Chartwebprem::RuntimePrimitives
  GRAPH = Chartwebprem::Batch6::F28LightragGraph

  def initialize(account:, user:, repo:)
    @account = account
    @user = user
    @repo = repo
    @graph = GRAPH.new(repo: repo)
  end

  def choices
    authorize!
    articles.order(:id).limit(100).select { |row| visible?(row) }.map { |row| row.slice(:id, :title) }
  end

  def query(seed_id, hops)
    raise ValidationError unless identifier?(seed_id) && hops.is_a?(Integer) && hops.between?(1, 3)

    authorize!
    seed = articles.find_by(id: seed_id)
    raise NotFoundError unless visible?(seed)

    edges = fetch_edges(seed, hops)
    offline = edges.nil?
    edges ||= fallback(seed)
    # The network round trip can outlive an account membership or publication.
    authorize!
    context_for(seed, hops, offline, edges)
  end

  private

  def context_for(seed, hops, offline, edges)
    sources = allowed_sources(seed, edges)
    result = @graph.traverse(edges, seed.id, hops, offline) do |edge|
      sources.key?(edge.fetch('from')) && sources.key?(edge.fetch('to'))
    end
    result[:citations].each { |item| item['source'] = sources.fetch(item.fetch('to')).slice(:id, :title, :slug, :locale) }
    result
  end

  def authorize!
    @repo.check_actor!(@account.id, @user.id)
    member = @account.account_users.administrator.find_by(user: @user)
    raise Pundit::NotAuthorizedError unless member

    @context = { account: @account, account_user: member, user: @user }
  end

  def articles
    Article.published.where(account_id: @account.id, portal_id: Portal.where(account_id: @account.id).select(:id))
  end

  def visible?(row)
    row && ArticlePolicy.new(@context, row).show?
  end

  def allowed_sources(seed, edges)
    ids = edges.flat_map { |edge| edge.values_at('from', 'to') }.uniq
    rows = articles.where(portal_id: seed.portal_id, id: ids + [seed.id]).select { |row| visible?(row) }.index_by(&:id)
    raise NotFoundError unless rows.key?(seed.id)

    rows
  end

  def fallback(seed)
    return [] unless seed.category_id

    articles.where(portal_id: seed.portal_id, category_id: seed.category_id, locale: seed.locale).where.not(id: seed.id)
            .order(:id).limit(10).pluck(:id).map { |id| { 'from' => seed.id, 'to' => id, 'relation' => 'same_category' } }
  end

  def fetch_edges(seed, hops)
    return if TenantDegradedRegistry.new.degraded?(@account.id)

    url = URI.parse(ENV.fetch('CHARTWEBPREM_R42_URL', ''))
    key = ENV.fetch("CHARTWEBPREM_R42_TOKEN_#{@account.id}", '')
    return unless url.is_a?(URI::HTTPS) && url.host && !url.userinfo && key.present?

    payload = { contract: GRAPH::CONTRACT_VERSION, tenant_id: @account.id, actor_id: @user.id,
                seed_article_id: seed.id, max_hops: hops, limit: GRAPH::MAX_EDGES }
    body = request(url, key, payload)
    decode(body, seed.id)
  rescue URI::InvalidURIError, Timeout::Error, IOError, SystemCallError, SocketError, OpenSSL::SSL::SSLError, JSON::ParserError, Net::ProtocolError
    nil
  end

  def request(url, key, payload)
    client = Net::HTTP.new(url.host, url.port)
    client.use_ssl = true
    client.open_timeout = 1.5
    client.read_timeout = client.write_timeout = 5
    request = Net::HTTP::Post.new(url, 'Content-Type' => 'application/json', 'Authorization' => "Bearer #{key}")
    request.body = payload.to_json
    bytes = +''.b
    client.request(request) do |response|
      raise CircuitOpenError unless response.is_a?(Net::HTTPSuccess)

      response.read_body do |chunk|
        raise CircuitOpenError if bytes.bytesize + chunk.bytesize > 262_144

        bytes << chunk
      end
    end
    JSON.parse(bytes)
  end

  def decode(data, seed_id)
    expected = { 'contract' => GRAPH::CONTRACT_VERSION, 'tenant_id' => @account.id, 'seed_article_id' => seed_id }
    raise CircuitOpenError unless data.is_a?(Hash) && data.except('edges') == expected

    edges = data['edges']
    raise CircuitOpenError unless valid_edges?(edges)

    edges.uniq.sort_by { |edge| edge.values_at('from', 'to', 'relation') }
  end

  def valid_edges?(edges)
    edges.is_a?(Array) && edges.size <= GRAPH::MAX_EDGES && edges.all? { |edge| valid_edge?(edge) }
  end

  def valid_edge?(edge)
    edge.is_a?(Hash) && edge.keys.sort == %w[from relation to] && identifier?(edge['from']) && identifier?(edge['to']) &&
      %w[related cites follows].include?(edge['relation'])
  end

  def identifier?(id)
    id.is_a?(Integer) && id.between?(1, 2_147_483_647)
  end
end
