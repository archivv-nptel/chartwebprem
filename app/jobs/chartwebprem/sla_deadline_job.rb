class Chartwebprem::SlaDeadlineJob < ApplicationJob
  queue_as :medium

  def perform(id = nil)
    due = Chartwebprem::SlaWatch.pending.where("(payload ->> 'due')::bigint <= ?", Time.current.to_i)
    unless id
      due.order(:updated_at).limit(200).pluck(:id).each { |key| self.class.perform_later(key) }
      return
    end

    event = due.find_by(id: id)
    return unless event

    execute_deadline(event)
  end

  private

  def execute_deadline(event)
    account = Account.find_by(id: event.tenant_id)
    user = account&.users&.find_by(id: event.payload['actor'])
    return event.with_lock { event.update!(status: 'cancelled') if event.status == 'scheduled' } unless user

    Chartwebprem::SlaWatch.new(account, user).fire(event)
  end
end
