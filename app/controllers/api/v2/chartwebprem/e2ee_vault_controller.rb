class Api::V2::Chartwebprem::E2eeVaultController < Api::V2::Chartwebprem::OperationsController
  FEATURE = ::Chartwebprem::Batch4::F18E2eeVault::FEATURE_ID
  PACKAGE = %w[attestation ciphertext].freeze
  rescue_from ForbiddenError do
    head :forbidden
  end
  rescue_from CircuitOpenError do
    render json: { code: 'OWN19_PROVIDER_UNAVAILABLE', retryable: true, degraded_fallback_used: false, correlation_id: request.request_id },
           status: :service_unavailable
  end

  def index
    render json: { items: service.list }
  end

  def show
    render json: service.get(record_id)
  end

  def stream
    service.authorize!('read')
    super
  end

  def create
    render_created service.create(fields(PACKAGE, PACKAGE), key)
  end

  def update
    expected = version
    render json: service.rotate(record_id, expected, fields(PACKAGE, PACKAGE))
  end

  def destroy
    expected = version
    raise ValidationError if @data.any?

    service.erase(record_id, expected)
    head :no_content
  end

  private

  def service
    @service ||= ::Chartwebprem::CompositionRoot.build_vault(account: Current.account, membership: Current.account_user)
  end
end
