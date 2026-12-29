class Api::V2::Chartwebprem::TelemetrySloController < Api::V2::Chartwebprem::OperationsController
  SERVICE = ::Chartwebprem::Batch3::F11TelemetrySlo
  FEATURE = SERVICE::FEATURE_ID
  CAPTURE = ::Chartwebprem::TelemetryCapture
  SETTINGS = %w[service_name head_sample_rate latency_threshold_ms cost_threshold_usd target_availability traces].freeze

  def index
    rows = service.list_windows(tenant_id: Current.account.id)
    stats = CAPTURE.new(Current.account.id).stats
    render json: stats.merge(windows: rows, enabled: CAPTURE.accounts.include?(Current.account.id))
  end

  def show
    render json: service.get_window(tenant_id: Current.account.id, id: record_id)
  end

  def create
    data = fields(SETTINGS, %w[service_name])
    row = service.create_window(**principal, **data.symbolize_keys, idempotency_key: key)
    render_created(row.fetch(:record))
  rescue ArgumentError
    raise ValidationError
  end

  def update
    expected = version
    data = fields(%w[head_sample_rate traces], %w[head_sample_rate])
    row = service.update_window(**principal, **data.symbolize_keys, id: record_id, expected_version: expected)
    render json: row.fetch(:record)
  rescue ArgumentError
    raise ValidationError
  end

  def destroy
    remove
  end

  def retry_failed
    raise ValidationError if @data.any?
    raise ConflictError unless CAPTURE.accounts.include?(Current.account.id)

    rows = CAPTURE.events.where(tenant_id: Current.account.id, status: 'failed').limit(100)
    rows.each { |row| row.with_lock { row.update!(status: 'pending', attempts: 0) if row.status == 'failed' } }
    ::Chartwebprem::TelemetryExportJob.perform_later(Current.account.id)
    render json: { requeued: rows.size }, status: :accepted
  end

  private

  def service
    @service ||= SERVICE.new(repo: repository)
  end
end
