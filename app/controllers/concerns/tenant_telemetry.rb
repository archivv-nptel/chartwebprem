require 'English'
module TenantTelemetry
  extend ActiveSupport::Concern

  private

  def capture_telemetry
    account = Current.account
    return yield unless account && ::Chartwebprem::TelemetryCapture.accounts.include?(account.id)

    start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    yield
  ensure
    record_telemetry(account.id, start, $ERROR_INFO) if start
  end

  def record_telemetry(tenant, start, exception)
    latency = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - start) * 1000
    status = exception || response.status >= 500 ? 'error' : 'ok'
    ::Chartwebprem::TelemetryCapture.new(tenant).observe(status: status, latency_ms: latency)
  rescue StandardError => e
    # Telemetry failure must not turn a committed customer operation into a retry.
    Rails.logger.error({ event: 'r07.telemetry.capture_failed', cause: e.class.name }.to_json)
  end
end
