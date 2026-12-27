class Api::V2::Chartwebprem::CopilotSidecarController < Api::V2::Chartwebprem::BaseController
  EVENT_TYPE = 'com.meridian.r21.ts_ai_agent_co_pilot_sidecar.v1'.freeze

  wrap_parameters format: []
  before_action :require_captain
  before_action :load_run, only: [:show, :events]

  rescue_from Core::Ts::CopilotSidecarSchema::InvalidRequest do
    render json: { error: 'invalid_copilot_request' }, status: :unprocessable_content
  end
  rescue_from Core::Ts::CopilotSidecarService::KeyConflict do
    render json: { error: 'idempotency_key_conflict' }, status: :conflict
  end
  rescue_from CopilotSidecarRun::InvalidChecksum do
    render json: { error: 'invalid_checkpoint' }, status: :conflict
  end

  rescue_from ActiveRecord::ConnectionTimeoutError do
    render json: {
      code: 'R21_STORE_UNAVAILABLE', retryable: true, degraded_fallback_used: false, correlation_id: request.request_id
    }, status: :service_unavailable
  end

  def show
    render json: snapshot
  end

  def create
    validate_body!
    key = request.headers['Idempotency-Key']
    payload = Core::Ts::CopilotSidecarSchema.compile!(request.request_parameters, key)
    conversation = Current.account.conversations.find_by!(display_id: payload.fetch('conversation_id'))
    authorize conversation, :show?
    service = ::Chartwebprem::Batch1::F01CopilotSidecar.new(Current.account_user, conversation)
    @run = service.submit(key: key, payload: payload)

    response.set_header('Location', api_v2_chartwebprem_copilot_run_path(@run, account_id: Current.account.id))
    render json: snapshot, status: @run.terminal? ? :ok : :accepted
  end

  # Send a finite batch. EventSource reconnects with Last-Event-ID, so idle
  # clients never hold a Rails thread or a database connection between updates.
  def events
    cursor = request.headers.fetch('Last-Event-ID', '0')
    raise Core::Ts::CopilotSidecarSchema::InvalidRequest unless cursor.match?(/\A\d\z/) && cursor.to_i <= @run.checkpoints.size

    pending = @run.checkpoints.drop(cursor.to_i)
    return head :no_content if pending.empty? && @run.terminal?

    buffer = StringIO.new("retry: 1000\n\n", 'a')
    stream = ActionController::Live::SSE.new(buffer, event: EVENT_TYPE)
    pending.each { |event| stream.write(event, id: event.fetch('id')) }
    render body: buffer.string, content_type: 'text/event-stream'
  end

  private

  def validate_body!
    raise Core::Ts::CopilotSidecarSchema::InvalidRequest unless request.media_type == 'application/json' && request.raw_post.bytesize <= 16.kilobytes
  end

  def required_permission
    'write'
  end

  def require_captain
    response.set_header('Cache-Control', 'private, no-store')
    head :forbidden unless Current.account.feature_enabled?('captain_tasks')
  end

  def load_run
    @run = Current.account_user.copilot_sidecar_runs.find_by!(id: params[:id], tenant_id: Current.account.id)
    authorize Current.account.conversations.find(@run.conversation_id), :show?
    @run.verify!
  end

  def snapshot
    {
      id: @run.id, version: @run.payload_json.fetch('version'), conversation_id: @run.payload_json.fetch('conversation_id'),
      status: @run.status, audit_checksum: @run.audit_checksum, checkpoints: @run.checkpoints,
      events_url: events_api_v2_chartwebprem_copilot_run_path(@run, account_id: Current.account.id)
    }
  end
end
