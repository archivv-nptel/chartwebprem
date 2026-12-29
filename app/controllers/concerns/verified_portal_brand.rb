module VerifiedPortalBrand
  extend ActiveSupport::Concern

  included do
    prepend_around_action :bind_verified_host
  end

  private

  def bind_verified_host
    brand = Chartwebprem::PortalBrand.lookup(request.host.downcase)
    return yield unless brand

    resolve_presentation(brand)
    return if performed?

    yield
  rescue Chartwebprem::RuntimePrimitives::NotFoundError, ActiveRecord::RecordNotFound
    raise unless @verified_host

    head :not_found
  rescue Chartwebprem::RuntimePrimitives::ValidationError, Chartwebprem::RuntimePrimitives::ConflictError
    head :service_unavailable
  ensure
    prevent_shared_brand_cache if @verified_host
  end

  def resolve_presentation(brand)
    @verified_host = true
    return head :not_found if request.query_parameters.keys.intersect?(%w[slug locale article_slug])

    request.session_options[:skip] = true
    @portal = brand.portal
    return head :not_found unless request.path_parameters[:slug] == @portal.slug

    @locale = published_locale
    @brand = brand.presentation(@portal, @locale)
    @brand_key = brand_key
  end

  def brand_key
    Digest::SHA256.hexdigest([@portal.id, @locale, @portal.ssl_settings['brand_revision']].to_json)
  end

  def published_locale
    path = request.path_parameters
    return @portal.articles.published.find_by!(slug: path[:article_slug]).public_locale if path[:article_slug]

    path[:locale] || @portal.default_locale
  end

  def prevent_shared_brand_cache
    response.set_header('Cache-Control', 'private, no-store')
    response.set_header('Vary', [response.get_header('Vary'), 'Host'].compact.join(', '))
    response.delete_header('Set-Cookie')
    response.delete_header('ETag')
  end

  def ensure_custom_domain_request
    super unless @verified_host
  end
end
