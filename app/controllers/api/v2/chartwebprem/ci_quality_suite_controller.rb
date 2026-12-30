class Api::V2::Chartwebprem::CiQualitySuiteController < Api::V2::Chartwebprem::OperationsController
  SERVICE = ::Chartwebprem::Batch3::F15CiQualitySuite
  FEATURE = SERVICE::FEATURE_ID

  def index
    render json: { items: service.list, schema: SERVICE::CONTRACT.schema }
  end

  def show
    render json: service.find(record_id)
  end

  def create
    render_created service.create_snapshot(schema, key)
  end

  def update
    expected = version
    render json: service.replace(record_id, expected, schema)
  end

  def evaluate
    result = service.evaluate(schema)
    render json: result, status: result['compatible'] ? :ok : :conflict
  end

  def destroy
    remove
  end

  private

  def schema
    fields(%w[candidate_schema], %w[candidate_schema]).fetch('candidate_schema')
  end

  def service
    @service ||= SERVICE.new(repo: repository, **principal)
  end
end
