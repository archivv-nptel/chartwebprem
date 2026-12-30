class Api::V2::Chartwebprem::SdkGrantsController < Api::V2::Chartwebprem::OperationsController
  SERVICE = ::Chartwebprem::Batch4::F16SdkGrants
  FEATURE = SERVICE::FEATURE_ID

  def index
    render json: { items: service.list, scopes: SERVICE::ALLOWED_SCOPES, targets: SERVICE::ALLOWED_TARGETS }
  end

  def show
    render json: service.get(record_id)
  end

  def create
    data = fields(%w[name scopes ttl_seconds sdk_targets], %w[name scopes])
    render_created service.create_grant(data, key)
  end

  def update
    expected = version
    render json: service.restrict(record_id, expected, fields(%w[scopes], %w[scopes]).fetch('scopes'))
  end

  def rotate
    expected = version
    input = fields(%w[ttl_seconds], %w[ttl_seconds])
    render_created service.rotate(record_id, expected, key, input.fetch('ttl_seconds'))
  end

  def destroy
    remove
  end

  private

  def service
    @service ||= ::Chartwebprem::CompositionRoot.build_sdk_grants(repo: repository, **principal)
  end
end
