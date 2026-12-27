class Api::V2::Chartwebprem::TroubleshooterTreesController < Api::V2::Chartwebprem::BaseController
  def show
    state = ::Chartwebprem::StateRecord.find_by!(tenant_id: Current.account.id, feature_id: 'R21-F70', id: request.path_parameters.fetch(:id))
    render json: ::Chartwebprem::Batch14::F70TroubleshooterTrees.validate!(state.payload).merge(version: state.version)
  end
end
