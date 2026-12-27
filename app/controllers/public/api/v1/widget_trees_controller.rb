class Public::Api::V1::WidgetTreesController < PublicController
  rescue_from Chartwebprem::RuntimePrimitives::ValidationError do
    head :unprocessable_content
  end

  def show
    response.set_header('Cache-Control', 'private, no-store')
    token = request.path_parameters.fetch(:website_token)
    widget = Channel::WebWidget.find_by!(website_token: token)
    return head :not_found unless widget.account.active? && widget.inbox&.account_id == widget.account_id

    state = Chartwebprem::StateRecord.find_by(tenant_id: widget.account_id, feature_id: 'R21-F70', status: 'active',
                                              entity_key: "widget.#{widget.id}")
    return head :no_content unless state && state.payload['publish'] == true

    render json: Chartwebprem::Batch14::F70TroubleshooterTrees.validate!(state.payload).merge(version: state.version)
  end
end
