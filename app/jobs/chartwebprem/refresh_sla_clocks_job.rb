class Chartwebprem::RefreshSlaClocksJob < ApplicationJob
  queue_as :scheduled_jobs

  def perform(account_id = nil, clock_id = nil)
    unless clock_id
      Chartwebprem::SlaClock.where(refresh_at: ..Time.current).find_each(batch_size: 250) do |row|
        self.class.perform_later(row.account_id, row.id)
      end
      return
    end

    row = Chartwebprem::SlaClock.find_by(id: clock_id, account_id: account_id)
    Chartwebprem::SlaClock.transaction { refresh(row) } if row
  end

  private

  # Take locks in the same order as ticket operations. The durable due row
  # survives interrupted dispatch. Redelivery rechecks the current revision.
  def refresh(row)
    account = Account.lock.find_by(id: row.account_id)
    return unless account

    member = account.account_users.lock.find_by(id: row.account_user_id)
    policy = Chartwebprem::StateRecord.lock.find_by(id: row.configuration_id, tenant_id: account.id, feature_id: 'R21-F52')
    ticket = account.conversations.lock.find_by(id: row.conversation_id)
    clock = Chartwebprem::SlaClock.lock.find_by(id: row.id, account_id: account.id, refresh_at: ..Time.current)
    return unless clock

    calculate(clock, account, member, policy, ticket)
  end

  def calculate(clock, account, member, policy, ticket)
    return block_clock(clock) unless eligible?(account, member, policy, ticket)
    return if member.id != clock.account_user_id || policy.id != clock.configuration_id

    Chartwebprem::Batch11::F52BusinessHoursSlaClock.new(ticket: ticket, configuration: policy, member: member).recalculate(clock)
  rescue Chartwebprem::RuntimePrimitives::ValidationError, Pundit::NotAuthorizedError
    block_clock(clock)
  end

  def eligible?(account, member, policy, ticket)
    account.active? && member&.administrator? && policy&.status == 'active' && ticket
  end

  def block_clock(clock)
    clock.update!(status: 'blocked', refresh_at: nil, deadline_at: nil)
  end
end
