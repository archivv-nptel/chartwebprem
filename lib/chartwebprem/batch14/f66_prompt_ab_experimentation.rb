class Chartwebprem::Batch14::F66PromptAbExperimentation < Chartwebprem::TicketOperation
  FEATURE = 'R21-F66'.freeze

  def evaluate
    split = treatment_percent
    assignment_for(split)
  end

  private

  def treatment_percent
    policy = settings('treatment_percent', 'enabled')
    split = integer(policy['treatment_percent'], 1..99)
    raise Invalid unless [true, false].include?(policy['enabled'])
    raise Conflict unless policy['enabled']

    split
  end

  def assignment_for(split)
    contact = ticket.account.contacts.lock.find(ticket.contact_id)
    raise Conflict if contact.blocked?

    key = Digest::SHA256.hexdigest([ticket.account_id, configuration.id, contact.id].to_json)
    assignment = experiment(key, split)
    { arm: assignment.assigned_arm, bucket: assignment.sticky_bucket, assignment_id: assignment.id,
      experiment: configuration.entity_key, first_exposure: assignment.previously_new_record? }
  end

  # The serialized setting and contact prevent two tickets for the same
  # customer from creating two first exposures, even with different keys.
  def experiment(key, split)
    Chartwebprem::PromptExperiment.find_or_create_by!(tenant_id: ticket.account_id, experiment_key: key) do |record|
      record.sticky_bucket = key.first(12).to_i(16) % 100
      record.assigned_arm = record.sticky_bucket < split ? 'treatment' : 'control'
    end
  end
end
