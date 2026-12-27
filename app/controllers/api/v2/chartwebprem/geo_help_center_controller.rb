class Api::V2::Chartwebprem::GeoHelpCenterController < Api::V2::Chartwebprem::BaseController
  def show
    portal = Current.account.portals.active.find_by!(slug: request.path_parameters.fetch(:portal_slug))
    exporter = ::Chartwebprem::Batch14::F68GeoHelpCenter.new(portal)
    content = exporter.index(1)
    render json: { public_export: exporter.published?, manifest: content, sha256: Digest::SHA256.hexdigest(content) }
  end
end
