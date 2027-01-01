# Periodic sweeps also recover interrupted runs. Each row is locked and its
# membership re-read immediately before computing a fresh scoped snapshot.
class Chartwebprem::RefreshReportsJob < ApplicationJob
  queue_as :scheduled_jobs
  SERVICE = Chartwebprem::Batch5::F23EmbeddedAnalytics

  def perform
    rows = Chartwebprem::StateRecord.where(feature_id: "operations.#{SERVICE::FEATURE_ID}", status: 'active')
    rows.find_each(batch_size: 100) { |row| refresh(row) }
  end

  private

  def refresh(row)
    account = Account.find_by(id: row.tenant_id)
    return unless account

    account.with_lock do
      row.lock!
      member = account.account_users.administrator.lock.find_by(id: row.payload.fetch('membership_id'), user_id: row.created_by)
      return revoke(row) unless member && account.active?
      return unless row.status == 'active' && Time.iso8601(row.payload.fetch('due_at')) <= Time.current

      update_report(account, member.user, row)
    end
  rescue ActiveRecord::RecordNotFound
    nil
  end

  def revoke(row)
    row.update!(status: 'revoked', payload: row.payload.except('report', 'digest'), version: row.version + 1)
  end

  def update_report(account, user, row)
    cadence = row.payload.fetch('cadence')
    data = Chartwebprem::ReportSnapshot.new(account: account, user: user).capture(SERVICE::PERIODS.fetch(cadence))
    payload = row.payload.merge('report' => data[:report], 'digest' => data[:digest], 'due_at' => SERVICE.next_run(cadence).iso8601)
    repo = Chartwebprem::Persistence::DomainRepository.new(account: account, user: user, feature: SERVICE::FEATURE_ID,
                                                           signing_secret: Chartwebprem::CompositionRoot.signing_secret!)
    repo.update_state(tenant_id: account.id, feature_id: SERVICE::FEATURE_ID, id: row.id, expected_version: row.version, payload: payload)
  end
end
