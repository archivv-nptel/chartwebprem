class Chartwebprem::RefreshRevenueTimersJob < ApplicationJob
  self.enqueue_after_transaction_commit = true
  queue_as :scheduled_jobs

  def perform(account_id, snapshot_id)
    snapshot = Chartwebprem::RevenueSlaPolicy.find_by(tenant_id: account_id, id: snapshot_id)
    return unless snapshot&.updated_at&.between?(5.minutes.ago, Time.current)

    account = Account.find_by(id: account_id)
    return unless account&.active?

    candidates(account, snapshot).find_each { |row| refresh(account, row, snapshot) }
  end

  private

  def candidates(account, snapshot)
    configs = Chartwebprem::StateRecord.where(tenant_id: account.id, feature_id: 'R21-F51', status: 'active')
    matching = configs.select { |config| config.payload['companies'].is_a?(Hash) && config.payload['companies'].value?(snapshot.account_external_id) }
    Chartwebprem::OperationReceipt.where(account_id: account.id, feature_id: 'R21-F51', configuration_id: matching.map(&:id),
                                         conversation_id: account.conversations.open.where(first_reply_created_at: nil).select(:id))
  end

  def refresh(account, row, snapshot)
    account.with_lock do
      member = account.account_users.administrator.lock.find_by(id: row.account_user_id)
      config = Chartwebprem::StateRecord.lock.find_by(id: row.configuration_id, tenant_id: account.id, status: 'active',
                                                      feature_id: row.feature_id, version: row.configuration_version)
      ticket = account.conversations.open.lock.find_by(id: row.conversation_id, first_reply_created_at: nil)
      next unless account.active? && member && config && ticket
      next unless linked?(config, ticket, snapshot)

      revise(row, ticket, config, member)
    end
  end

  def linked?(config, ticket, snapshot)
    contact = ticket.account.contacts.find_by(id: ticket.contact_id)
    contact && config.payload['companies'][contact.company_id.to_s] == snapshot.account_external_id
  end

  def revise(row, ticket, config, member)
    row.lock!
    engine = Chartwebprem::Batch11::F51RevenueSlaEngine
    result = engine.new(ticket: ticket, configuration: config, member: member).evaluate
    return if row.result.fetch('source_at') >= result.fetch('source_at')

    row.update!(result: result.merge('previous_deadline' => row.result.fetch('deadline')))
    engine.publish_deadline(row)
  end
end
