# Only cite synchronized text that still matches an eligible public Help Center
# article. A delta can update the replica but cannot publish source material.
class Chartwebprem::PublishedContext
  def initialize(account, portal_id)
    @portal = account.portals.find_by(id: portal_id)
    raise Chartwebprem::RuntimePrimitives::NotFoundError unless @portal
  end

  def eligible(rows)
    return [] if @portal.archived? || @portal.search_indexing_disabled?

    sources = matching_titles(rows)
    rows.select do |row|
      payload = row.fetch(:payload)
      source = sources.fetch(payload.fetch('title'), []).find { |article| article.content.to_s.strip == payload.fetch('body') }
      next false unless source

      references[row[:id]] = { source_id: source.id, portal_id: @portal.id, revision: source.updated_at.utc.iso8601(6) }
    end
  end

  def references
    @references ||= {}
  end

  private

  def matching_titles(rows)
    titles = rows.map { |row| row[:payload].fetch('title') }
    visible.where(title: titles).order(:id).limit(200).group_by(&:title)
  end

  def visible
    locales = @portal.public_locale_codes
    scope = @portal.articles.published.left_joins(:category).where(articles: { account_id: @portal.account_id, locale: locales })
    scope = scope.where("COALESCE(articles.meta ->> 'noindex', 'false') = 'false'")
    direct = scope.where(articles: { category_id: nil })
    grouped = scope.where(categories: { account_id: @portal.account_id, portal_id: @portal.id, locale: locales })
    direct.or(grouped)
  end
end
