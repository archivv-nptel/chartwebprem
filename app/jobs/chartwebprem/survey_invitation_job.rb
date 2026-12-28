class Chartwebprem::SurveyInvitationJob < ApplicationJob
  queue_as :medium
  INVITATION = Chartwebprem::SurveyInvitation
  PUBLISHER = Chartwebprem::SurveyPublisher
  LIMIT = 8

  def perform(id = nil)
    return dispatch unless id

    row = INVITATION.events.find_by(id: id)
    return unless row && claim(row)

    publish(row)
  end

  private

  def dispatch
    pending.order(:updated_at).limit(500).pluck(:id).each { |id| self.class.perform_later(id) }
  end

  def pending
    scope = INVITATION.events
    scope.where(status: 'pending', updated_at: ..Time.current).or(scope.where(status: 'sending', updated_at: ...1.minute.ago))
  end

  def claim(row)
    row.with_lock do
      next false unless pending.exists?(id: row.id)

      row.update!(status: 'sending', attempts: row.attempts + 1)
    end
  end

  def publish(row)
    ticket = Conversation.find_by(account_id: row.tenant_id, id: row.payload['ticket'])
    return finish(row, 'cancelled') unless ticket && INVITATION.new(ticket).deliverable?(row)
    return postpone(row) if degraded?(row)

    PUBLISHER.new.call(row)
    breaker.record_success(bucket(row))
    finish(row, 'delivered')
  rescue PUBLISHER::Unavailable
    breaker.record_failure(bucket(row))
    postpone(row)
  end

  def breaker
    @breaker ||= Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
  end

  def bucket(row)
    "r22-surveys:#{row.tenant_id}:#{row.payload.fetch('destination')}"
  end

  def degraded?(row)
    Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new.degraded?(row.tenant_id) || breaker.open?(bucket(row))
  end

  def finish(row, status, due = Time.current)
    attempt = row.attempts
    row.with_lock do
      next false unless row.status == 'sending' && row.attempts == attempt

      row.update!(status: status, updated_at: due)
    end
  end

  def postpone(row)
    return finish(row, 'failed') if row.attempts >= LIMIT

    delay = INVITATION::SERVICE.backoff(attempt: row.attempts, seed: row.id).fetch(:delay_ms).fdiv(1000).seconds
    delay = 31.seconds if degraded?(row)
    self.class.set(wait: delay).perform_later(row.id) if finish(row, 'pending', Time.current + delay)
  end
end
