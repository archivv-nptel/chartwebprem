# A checkpoint pins article revisions. Never persist customer queries or
# bodies here. Both rankers receive the same live allowlist, also checked
# after the remote call and immediately before returning a title or path.
class Chartwebprem::SearchCorpus
  include Chartwebprem::RuntimePrimitives

  def initialize(tenant, portal_id)
    @tenant = tenant
    @portal = Portal.active.find_by!(account_id: tenant, id: portal_id)
    raise NotFoundError unless @portal.account.active? && @portal.account.feature_enabled?('help_center')
    raise NotFoundError if @portal.search_indexing_disabled?
  end

  def checkpoint(after_id = 0)
    raise ValidationError unless after_id.is_a?(Integer) && after_id.between?(0, 2_147_483_647)

    rows = visible.where('articles.id > ?', after_id).order(:id).limit(101).pluck(:id, :updated_at)
    raise ValidationError if rows.empty?

    cursor = rows[99].first if rows.size > 100

    versions = rows.first(100).to_h { |id, stamp| [id.to_s, stamp.utc.iso8601(6)] }
    { 'portal_id' => @portal.id, 'after_id' => after_id, 'next_after_id' => cursor, 'versions' => versions,
      'digest' => Digest::SHA256.hexdigest(versions.to_json) }
  end

  def eligible(snapshot)
    versions = snapshot.fetch('versions')
    raise ConflictError unless Digest::SHA256.hexdigest(versions.sort_by { |id, _| id.to_i }.to_h.to_json) == snapshot.fetch('digest')

    visible.where(id: versions.keys).pluck(:id, :updated_at).filter_map do |id, stamp|
      id if versions[id.to_s] == stamp.utc.iso8601(6)
    end.sort
  end

  def remote_enabled?
    return false unless ENV.fetch('CHARTWEBPREM_R24_SEARCH_ACCOUNTS', '').split(',').map(&:strip).include?(@tenant.to_s)

    state = Chartwebprem::StateRecord.find_by(tenant_id: @tenant, feature_id: 'R21-F68', entity_key: "portal.#{@portal.id}", status: 'active')
    state&.payload == { 'publish' => true }
  end

  def documents(ids)
    visible.where(id: ids).pluck(:id, :title, Arel.sql('LEFT(articles.content, 8192)')).to_h do |id, title, content|
      [id, "#{title} #{content}"]
    end
  end

  def present(ids, snapshot)
    valid = eligible(snapshot)
    items = visible.where(id: ids & valid).pluck(:id, :title, :slug, :updated_at).filter_map do |id, title, slug, stamp|
      entry = { id: id, title: title, path: "/hc/#{ERB::Util.url_encode(@portal.slug)}/articles/#{ERB::Util.url_encode(slug)}" }
      [id, entry] if snapshot['versions'][id.to_s] == stamp.utc.iso8601(6)
    end
    found = items.to_h
    ids.filter_map { |id| found[id] }
  end

  private

  def visible
    locales = @portal.public_locale_codes
    articles = @portal.articles.published.left_joins(:category).where(articles: { account_id: @tenant })
    articles = articles.where("COALESCE(articles.meta ->> 'noindex', 'false') = 'false'")
    direct = articles.where(articles: { category_id: nil, locale: locales })
    categorized = articles.where(categories: { account_id: @tenant, portal_id: @portal.id, locale: locales })
    direct.or(categorized)
  end
end
