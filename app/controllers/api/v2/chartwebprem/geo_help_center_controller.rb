class Api::V2::Chartwebprem::GeoHelpCenterController < Api::V2::Chartwebprem::BaseController
  before_action :bind_consumer, only: %i[changes acknowledge]

  def show
    portal = Current.account.portals.active.find_by!(slug: request.path_parameters.fetch(:portal_slug))
    exporter = ::Chartwebprem::Batch14::F68GeoHelpCenter.new(portal)
    content = exporter.index(1)
    render json: { public_export: exporter.published?, manifest: content, sha256: Digest::SHA256.hexdigest(content) }
  end

  def changes
    render json: { items: @index_changes.pending }
  end

  def acknowledge
    render json: @index_changes.acknowledge(request.path_parameters.fetch(:event_id))
  end

  private

  def bind_consumer
    destination = request.path_parameters.fetch(:destination)
    raise ActiveRecord::RecordNotFound unless ::Chartwebprem::PortalReindex::DESTINATIONS.include?(destination)

    publisher = ENV.fetch("CHARTWEBPREM_#{destination}_INDEX_USER_ID", '')
    return head :forbidden unless authenticate_by_access_token? && publisher == Current.account_user.user_id.to_s

    @index_changes = ::Chartwebprem::PortalReindex.new(Current.account, destination)
  end
end
