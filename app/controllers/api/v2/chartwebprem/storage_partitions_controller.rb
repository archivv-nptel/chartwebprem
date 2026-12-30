class Api::V2::Chartwebprem::StoragePartitionsController < Api::V2::Chartwebprem::OperationsController
  FEATURE = ::Chartwebprem::Batch4::F17StoragePartitions::FEATURE_ID

  rescue_from CircuitOpenError do
    render json: { code: 'CORE_PROVIDER_UNAVAILABLE', retryable: true, degraded_fallback_used: false, correlation_id: request.request_id },
           status: :service_unavailable
  end

  def index
    render json: { items: service.list }
  end

  def show
    render json: service.get(record_id)
  end

  def create
    days = fields(%w[retention_days], %w[retention_days]).fetch('retention_days')
    render_created service.capture(days, key)
  end

  def restore
    expected = version
    raise ValidationError if @data.any?

    render json: service.restore(record_id, expected)
  end

  def destroy
    expected = version
    raise ValidationError if @data.any?

    service.expire(record_id, expected)
    head :no_content
  end

  private

  def service
    @service ||= ::Chartwebprem::CompositionRoot.build_archive(repo: repository, account: Current.account, actor_id: Current.account_user.user_id)
  end
end
