class Chartwebprem::Batch11::F54PredictiveSlaSwarm < Chartwebprem::TicketOperation
  FEATURE = 'R21-F54'.freeze

  def evaluate
    policy = settings('target_minutes', 'manager_id', 'backlog_threshold')
    manager_id = integer(policy['manager_id'], 1..2_147_483_647)
    ticket.account.account_users.administrator.find_by!(user_id: manager_id)
    deadline = ticket.created_at.utc + integer(policy['target_minutes'], 1..10_080).minutes
    threshold = integer(policy['backlog_threshold'], 1..100_000)
    raise Conflict unless ticket.open? && !ticket.first_reply_created_at && deadline > now

    scheduled_check(deadline, manager_id, threshold)
  end

  def scheduled_check(deadline, manager_id, threshold)
    unique_effect!(ticket.id, configuration.id, configuration.version, deadline.to_i)
    { deadline: deadline.iso8601(6), manager_id: manager_id, backlog_threshold: threshold,
      check_at: [deadline - 15.minutes, now].max.iso8601(6), status: 'scheduled' }
  end

  def execute!(key)
    record, status = super
    if status == :created
      Chartwebprem::BreachWatchJob.set(wait_until: Time.iso8601(record.result.fetch('check_at'))).perform_later(ticket.account_id, record.id)
    end
    [record, status]
  end
end
