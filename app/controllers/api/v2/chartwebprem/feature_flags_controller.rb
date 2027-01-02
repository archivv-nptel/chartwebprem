class Api::V2::Chartwebprem::FeatureFlagsController < Api::V2::Chartwebprem::OperationsController
  FEATURE = ::Chartwebprem::Batch5::F25FeatureFlags::FEATURE_ID
  INPUT = (::Chartwebprem::Batch5::F25FeatureFlags::FIELDS + ['signature']).freeze

  def index
    render json: service.list
  end

  def show
    render json: service.read(record_id)
  end

  def create
    render_created(service.publish(fields(INPUT, INPUT), key))
  end

  def disable
    expected = version
    raise ValidationError if @data.any?

    render json: service.disable(record_id, expected)
  end

  private

  def service
    ::Chartwebprem::CompositionRoot.build_rollouts(account: Current.account, user: Current.account_user.user, repo: repository)
  end
end
