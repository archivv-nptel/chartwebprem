class Api::V2::Chartwebprem::EdgePerfController < Api::V2::Chartwebprem::OperationsController
  FEATURE = ::Chartwebprem::Batch5::F21EdgePerf::FEATURE_ID

  def index
    render json: service.dashboard
  end

  def show
    render json: service.find(record_id)
  end

  def create
    input = fields(%w[article_id version], %w[article_id version])
    render_created(service.run(input.fetch('article_id'), input.fetch('version'), key))
  end

  def stream
    entries = service.stream(request.headers['Last-Event-ID'].presence || '0')
    response.set_header('X-Accel-Buffering', 'no')
    response.content_type = 'text/event-stream'
    self.response_body = entries.presence || [": caught up\n\n"]
  end

  private

  def service
    @service ||= ::Chartwebprem::CompositionRoot.build_edge_perf(repo: repository, account: Current.account, user: Current.account_user.user)
  end
end
