class Api::V2::Chartwebprem::EmbeddedAnalyticsController < Api::V2::Chartwebprem::OperationsController
  FEATURE = ::Chartwebprem::Batch5::F23EmbeddedAnalytics::FEATURE_ID

  def index
    render json: service.index
  end

  def create
    input = fields(%w[cadence], %w[cadence])
    render_created(service.schedule(input['cadence'], key))
  end

  def destroy
    expected = version
    raise ValidationError if @data.any?

    service.remove(record_id, expected)
    head :no_content
  end

  def embed
    input = fields(%w[proof], %w[proof])
    render json: service.embed(input['proof'])
  end

  private

  def service
    ::Chartwebprem::CompositionRoot.build_analytics(account: Current.account, user: Current.account_user.user, repo: repository)
  end
end
