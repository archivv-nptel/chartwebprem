class Chartwebprem::Batch10::F46ReopenGuard < Chartwebprem::TicketOperation
  FEATURE = 'R21-F46'.freeze

  def evaluate
    policy = delivery_policy
    raise Invalid unless policy['window_hours'] == 72
    raise Conflict unless ticket.resolved?

    resolution = ReportingEvent.where(account_id: ticket.account_id, conversation_id: ticket.id, name: 'conversation_resolved')
                               .where.not(event_end_time: nil).order(event_end_time: :desc, id: :desc).first
    raise Conflict unless resolution && resolution.event_end_time <= now

    schedule(resolution).merge(delivery: policy.key?('widget_text') ? 'widget' : 'outbox')
  end

  def execute!(key)
    record, status = super
    if status == :created
      Chartwebprem::FollowUpCheckJob.set(wait_until: Time.iso8601(record.result.fetch('due_at'))).perform_later(ticket.account_id, record.id)
    end
    [record, status]
  end

  private

  def delivery_policy
    return settings('window_hours') unless configuration.payload.is_a?(Hash) && configuration.payload.key?('widget_text')

    policy = settings('window_hours', 'widget_text')
    text = policy['widget_text']
    raise Invalid unless approved_text?(text)
    raise Conflict unless ticket.account.inboxes.find(ticket.inbox_id).web_widget?

    policy
  end

  def approved_text?(text)
    text.is_a?(String) && text.strip.present? && text.bytesize <= 500 && text.exclude?('<') && text.exclude?('{{')
  end

  def schedule(resolution)
    due = resolution.event_end_time.utc + 72.hours
    raise Conflict if due <= now

    unique_effect!(ticket.id, resolution.id)
    { resolution_id: resolution.id, due_at: due.iso8601(6), status: 'scheduled', billing_eligible: false }
  end
end
