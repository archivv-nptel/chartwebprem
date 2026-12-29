class Chartwebprem::WorkflowDeliveryJob < ApplicationJob
  queue_as :low
  BRIDGE = Chartwebprem::Batch3::F13CloudeventsBridge
  TRANSPORT = Chartwebprem::ContractTransport
  LIMIT = 5

  def perform(tenant = nil)
    return BRIDGE.accounts.each { |id| self.class.perform_later(id) } unless tenant
    return unless BRIDGE.accounts.include?(tenant) && Account.exists?(id: tenant, status: :active)
    return if Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new.degraded?(tenant)

    @events = BRIDGE.events(tenant)
    @receiver = Chartwebprem::WorkflowReceiver.new
    20.times do
      event = claim
      return unless event

      deliver(event)
    end
    self.class.perform_later(tenant)
  end

  private

  def claim
    ready = @events.where(status: 'pending', updated_at: ..Time.current)
    expired = @events.where(status: 'sending', updated_at: ...1.minute.ago)
    @events.transaction do
      row = ready.or(expired).order(:updated_at, :id).lock('FOR UPDATE SKIP LOCKED').first
      next unless row

      if row.status == 'sending' && (row.attempts % LIMIT).zero?
        row.update!(status: 'dead')
        next
      end
      row.update!(attempts: row.attempts + 1, status: 'sending')
      row
    end
  end

  def deliver(row)
    receipt = @receiver.deliver(row)
    finish(row) { row.update!(status: 'delivered', payload: row.payload.merge('receipt' => receipt)) }
  rescue TRANSPORT::Rejected
    finish(row) { row.update!(status: 'dead') }
  rescue TRANSPORT::Unavailable
    finish(row) { postpone(row) }
  end

  def finish(row)
    attempt = row.attempts
    row.with_lock do
      yield if row.status == 'sending' && row.attempts == attempt
    end
  end

  def postpone(row)
    retry_number = row.attempts % LIMIT
    return row.update!(status: 'dead') if retry_number.zero?

    row.update!(status: 'pending', updated_at: Time.current + ((2**retry_number) + rand(5)).seconds)
  end
end
