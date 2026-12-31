class Api::V2::Chartwebprem::CrdtCollabController < Api::V2::Chartwebprem::OperationsController
  FEATURE = ::Chartwebprem::Batch5::F22CrdtCollab::FEATURE_ID

  def create
    raise ValidationError if @data.any?

    render json: service.session
  end

  def update
    payload = fields(%w[checkpoint version], %w[checkpoint version])
    render json: service.save(payload.fetch('checkpoint'), payload.fetch('version'))
  end

  private

  def configuration_permission
    'write'
  end

  def service
    ::Chartwebprem::CompositionRoot.build_collaboration(account: Current.account, user: Current.account_user.user,
                                                        display_id: request.path_parameters[:display_id])
  end
end
