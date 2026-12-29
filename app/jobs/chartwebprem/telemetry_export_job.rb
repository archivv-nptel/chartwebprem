class Chartwebprem::TelemetryExportJob < ApplicationJob
  queue_as :low
  CAPTURE = Chartwebprem::TelemetryCapture
  EXPORTER = Chartwebprem::TelemetryExporter
  MAX_ATTEMPTS = 8

  def perform(tenant = nil)
    return CAPTURE.accounts.each { |account| self.class.perform_later(account) } unless tenant
    return unless CAPTURE.accounts.include?(tenant) && Account.exists?(id: tenant, status: :active)

    @tenant = tenant
    @bucket = "r07:#{tenant}"
    @capture = CAPTURE.new(tenant)
    @breaker = Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
    @capture.flush
    return if @breaker.open?(@bucket)

    rows = claim
    transmit(rows) if rows.any?
  end

  private

  def pending
    scope = CAPTURE.events.where(tenant_id: @tenant)
    scope.where(status: 'pending', updated_at: ..Time.current).or(scope.where(status: 'sending', updated_at: ...1.minute.ago))
  end

  def claim
    CAPTURE.events.transaction do
      rows = pending.order(:updated_at, :id).limit(100).lock('FOR UPDATE SKIP LOCKED').to_a
      rows.select do |row|
        if row.payload_sha256 == @capture.checksum(row.payload, row.id)
          row.update!(status: 'sending', attempts: row.attempts + 1)
        else
          row.update!(status: 'corrupt')
          false
        end
      end
    end
  end

  def transmit(rows)
    EXPORTER.new.call(@tenant, rows)
    finish(rows, true)
    @breaker.record_success(@bucket)
    self.class.perform_later(@tenant) if rows.size == 100 || pending.exists?
  rescue EXPORTER::Unavailable
    finish(rows, false)
    @breaker.record_failure(@bucket)
  end

  def finish(rows, success)
    rows.each do |row|
      attempt = row.attempts
      row.with_lock do
        next unless row.status == 'sending' && row.attempts == attempt

        success ? row.update!(status: 'delivered') : postpone(row)
      end
    end
  end

  def postpone(row)
    return row.update!(status: 'failed') if row.attempts >= MAX_ATTEMPTS

    delay = (2**row.attempts) + rand(5)
    row.update!(status: 'pending', updated_at: Time.current + delay.seconds)
  end
end
