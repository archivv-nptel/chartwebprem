class Public::Api::V1::Portals::ExportsController < PublicController
  before_action :prevent_caching
  before_action :ensure_custom_domain_request
  before_action :load_public_portal
  before_action :ensure_portal_feature_enabled

  rescue_from Chartwebprem::RuntimePrimitives::ValidationError do
    head :service_unavailable
  end

  def show
    page = request.query_parameters.fetch('page', '1')
    return head :bad_request unless page.is_a?(String) && page.match?(/\A[1-9]\d{0,3}\z/)

    exporter = Chartwebprem::Batch14::F68GeoHelpCenter.new(@portal)
    return head :not_found unless exporter.published?

    render plain: exporter.index(page.to_i), content_type: 'text/plain; charset=utf-8'
  end

  private

  def prevent_caching
    response.set_header('Cache-Control', 'private, no-store')
    response.set_header('X-Content-Type-Options', 'nosniff')
  end

  def load_public_portal
    @portal ||= Portal.active.find_by!(slug: params[:slug])
    head :not_found unless @portal.slug == params[:slug] && !@portal.archived?
  end
end
