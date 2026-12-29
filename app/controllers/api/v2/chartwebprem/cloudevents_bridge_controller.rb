class Api::V2::Chartwebprem::CloudeventsBridgeController < Api::V2::Chartwebprem::OperationsController
  BRIDGE = ::Chartwebprem::Batch3::F13CloudeventsBridge
  FEATURE = BRIDGE::FEATURE_ID

  rescue_from ::Chartwebprem::ContractTransport::Unavailable do
    render json: { error: 'destination_unavailable' }, status: :service_unavailable
  end

  def index
    render json: { enabled: BRIDGE.accounts.include?(Current.account.id), events: events.order(created_at: :desc).limit(100).map do |row|
      bridge.summary(row)
    end }
  end

  def show
    render json: bridge.summary(events.find(record_id))
  end

  def create
    id = fields(%w[policy_id], %w[policy_id])['policy_id']
    raise ValidationError unless id.is_a?(Integer) && id.between?(1, (2**63) - 1)

    render_created bridge.enqueue_event(repo: repository, actor: principal[:actor_id], policy_id: id, key: key)
  end

  def redrive
    expected = version
    raise ValidationError if @data.any?

    render json: bridge.retry_event(record_id, expected)
  end

  def stream
    response.content_type = 'text/event-stream'
    self.response_body = events.order(updated_at: :desc).limit(50).map do |row|
      ::Chartwebprem::RuntimePrimitives.format_sse(event: 'workflow.progress', data: bridge.summary(row),
                                                   id: "#{row.id}-#{row.attempts}-#{row.status}")
    end.presence || [": idle\n\n"]
  end

  private

  def events
    BRIDGE.events(Current.account.id)
  end

  def bridge
    @bridge ||= BRIDGE.new(Current.account.id)
  end
end
