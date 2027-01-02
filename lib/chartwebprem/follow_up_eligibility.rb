class Chartwebprem::FollowUpEligibility
  attr_reader :ticket, :policy

  def initialize(record)
    @record = record
    @account = record.account
  end

  # Invoke inside the account and receipt transaction at BOTH boundaries.
  def check
    return 'cancelled' unless active?

    @ticket = @account.conversations.lock.find_by(id: @record.conversation_id)
    return 'reopened' unless ticket&.resolved? && same_resolution?
    return 'suppressed' unless consent?
    return 'expired' if Time.current >= Time.iso8601(@record.result.fetch('due_at')) + 1.hour

    nil
  end

  private

  def active?
    @policy = Chartwebprem::StateRecord.lock.find_by(tenant_id: @account.id, feature_id: @record.feature_id, status: 'active',
                                                     id: @record.configuration_id, version: @record.configuration_version)
    @account.active? && policy && @account.account_users.administrator.lock.find_by(id: @record.account_user_id)
  end

  def consent?
    contact = @account.contacts.lock.find_by(id: ticket.contact_id)
    return false unless contact && !contact.blocked? && contact.custom_attributes&.fetch('allow_resolution_follow_up', false) == true

    !Chartwebprem::ReopenGuard.exists?(tenant_id: @account.id, ticket_id: ticket.id.to_s, customer_opted_out: true)
  end

  def same_resolution?
    latest = ReportingEvent.where(account_id: @account.id, conversation_id: ticket.id, name: 'conversation_resolved')
                           .where.not(event_end_time: nil).order(event_end_time: :desc, id: :desc).first
    return false unless latest && latest.id == @record.result.fetch('resolution_id')

    latest.event_end_time.utc + 72.hours == Time.iso8601(@record.result.fetch('due_at'))
  end
end
