class Chartwebprem::SlaClock < ApplicationRecord
  self.table_name = 'chartwebprem_sla_clocks'

  belongs_to :account
  belongs_to :conversation
  belongs_to :account_user
  belongs_to :configuration, class_name: 'Chartwebprem::StateRecord'
  has_many :pauses, class_name: 'Chartwebprem::SlaPause', foreign_key: :clock_id, inverse_of: :clock, dependent: :delete_all

  validates :status, inclusion: { in: %w[running paused resolved breached recalculating blocked] }
  validate :same_workspace

  def self.calendar_changed!(setting)
    return unless setting.feature_id == 'R21-F52'

    where(account_id: setting.tenant_id, configuration_id: setting.id).includes(:configuration, :account_user, :conversation).find_each do |clock|
      clock.update!(status: 'recalculating', deadline_at: nil, refresh_at: Time.current)
    end
  end

  def self.status_changed!(ticket)
    clock = lock.find_by(account_id: ticket.account_id, conversation_id: ticket.id)
    return unless clock

    at = [ticket.status_changed_at, clock.measured_at].compact.max
    clock.record_transition!(ticket, at)
    clock.update!(status: 'recalculating', deadline_at: nil, refresh_at: Time.current)
  end

  def record_transition!(ticket, at)
    current = pauses.find_by(ended_at: nil)
    actor = transition_actor
    stopping = ticket.snoozed? || ticket.resolved?
    return if stopping && current&.reason == ticket.status

    at = [at, current.started_at].max if current
    current&.update!(ended_at: at, ended_by: actor)
    pauses.create!(reason: ticket.status, started_at: at, started_by: actor) if stopping
  end

  def snapshot
    slice(:status, :deadline_at, :refresh_at, :measured_at, :elapsed_seconds, :target_seconds, :configuration_version)
  end

  private

  def transition_actor
    Current.user&.id
  end

  def same_workspace
    tenants = [configuration&.tenant_id, conversation&.account_id, account_user&.account_id]
    return if account_id && tenants.uniq == [account_id] && configuration.feature_id == 'R21-F52'

    errors.add(:account_id, :invalid)
  end
end
