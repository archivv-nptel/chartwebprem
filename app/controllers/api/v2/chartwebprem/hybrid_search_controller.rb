class Api::V2::Chartwebprem::HybridSearchController < Api::V2::Chartwebprem::OperationsController
  SERVICE = ::Chartwebprem::Batch3::F14HybridSearch
  FEATURE = SERVICE::FEATURE_ID

  def index
    render json: { checkpoints: service.list }
  end

  def show
    render json: service.find(record_id)
  end

  def create
    id = fields(%w[portal_id after_id], %w[portal_id])['portal_id']
    raise ValidationError unless id.is_a?(Integer) && id.between?(1, (2**31) - 1)

    render_created service.create_checkpoint(id, key, @data.fetch('after_id', 0))
  end

  def update
    expected = version
    raise ValidationError unless @data.empty?

    render json: service.refresh(record_id, expected)
  end

  def search
    expected = version
    data = fields(%w[query query_vector top_k], %w[query])
    validate_text(data['query'], 512)
    render json: service.query(record_id, expected, data)
  end

  def destroy
    remove
  end

  private

  def service
    @service ||= SERVICE.new(repo: repository, **principal)
  end
end
