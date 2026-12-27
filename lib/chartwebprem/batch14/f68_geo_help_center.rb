class Chartwebprem::Batch14::F68GeoHelpCenter
  PAGE_SIZE = 100

  def initialize(portal)
    @portal = portal
  end

  def published?
    return false if @portal.archived? || !@portal.account.active? || @portal.search_indexing_disabled?

    state = Chartwebprem::StateRecord.find_by(tenant_id: @portal.account_id, feature_id: 'R21-F68',
                                              entity_key: "portal.#{@portal.id}", status: 'active')
    state&.payload == { 'publish' => true }
  end

  def index(page)
    offset = (page - 1) * PAGE_SIZE
    articles = visible.order(:id).offset(offset).limit(PAGE_SIZE + 1).pluck(:slug, :title)
    lines = ["# #{title(@portal.name)}", '', '## Articles', '']
    articles.first(PAGE_SIZE).each do |slug, heading|
      lines << "- [#{title(heading)}](#{root}/articles/#{ERB::Util.url_encode(slug)}.md)"
    end
    lines << "\n[More articles](#{root}/llms.txt?page=#{page + 1})" if articles.length > PAGE_SIZE
    "#{lines.join("\n")}\n"
  end

  def visible
    locales = @portal.public_locale_codes
    articles = @portal.articles.published.left_joins(:category).where(articles: { account_id: @portal.account_id })
    articles = articles.where("COALESCE(articles.meta ->> 'noindex', 'false') = 'false'")
    direct = articles.where(articles: { category_id: nil, locale: locales })
    categorized = articles.where(categories: { account_id: @portal.account_id, portal_id: @portal.id, locale: locales })
    direct.or(categorized)
  end

  private

  def root
    uri = public_origin
    "#{uri.scheme}://#{uri.authority}/hc/#{ERB::Util.url_encode(@portal.slug)}"
  end

  def public_origin
    uri = parse_origin
    raise Chartwebprem::RuntimePrimitives::ValidationError if uri.query || uri.fragment
    raise Chartwebprem::RuntimePrimitives::ValidationError unless ['', '/'].include?(uri.path)
    raise Chartwebprem::RuntimePrimitives::ValidationError unless uri.is_a?(URI::HTTP) && uri.host.present? && !uri.userinfo

    uri
  end

  def parse_origin
    host = @portal.custom_domain.present? ? "https://#{@portal.custom_domain}" : ChatwootApp.help_center_root
    URI.parse(host.to_s)
  rescue URI::InvalidURIError
    raise Chartwebprem::RuntimePrimitives::ValidationError
  end

  def title(text)
    text.to_s.gsub(/[[:cntrl:]<>\[\]\\]/, ' ').squish.truncate(200)
  end
end
