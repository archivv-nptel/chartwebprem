class Chartwebprem::Batch11::F53SkillsRoutingEngine < Chartwebprem::TicketOperation
  FEATURE = 'R21-F53'.freeze

  def evaluate
    load_profiles
    inbox = available_inbox
    chosen = candidate(inbox)
    raise Conflict unless chosen

    ticket.update!(assignee_id: chosen.fetch(:assignee_id))
    chosen.merge(wait_seconds: [(now - ticket.created_at).to_i, 0].max, language: @language, skills: @skills,
                 priority: ticket.priority, inputs: @feed ? 'R38/R18' : 'policy')
  end

  private

  def available_inbox
    raise Conflict unless ticket.open? && ticket.assignee_id.nil? && ticket.assignee_agent_bot_id.nil?

    inbox = ticket.account.inboxes.lock.find(ticket.inbox_id)
    raise Conflict if inbox.enable_auto_assignment? || waiting_ahead?(inbox)

    inbox
  end

  def load_profiles
    if configuration.payload.is_a?(Hash) && configuration.payload['source'] == 'R38/R18'
      policy = settings('source', 'agents')
      @feed = Chartwebprem::RoutingInputs.new(ticket, now)
      requirements = @feed.classification
      shifts = @feed.shifts
      @agents = profiles(policy['agents']).slice(*shifts)
    else
      requirements = settings('language', 'skills', 'agents')
      @agents = profiles(requirements['agents'])
    end
    @language = label(requirements['language'])
    @skills = labels(requirements['skills'])
  end

  def label(value)
    raise Invalid unless value.is_a?(String) && value.match?(/\A[a-zA-Z0-9_.-]{1,60}\z/)

    value.downcase
  end

  def labels(value)
    array(value, 1..32).map { |entry| label(entry) }.uniq
  end

  def profiles(rows)
    output = {}
    array(rows, 1..100).each do |row|
      raise Invalid unless row.is_a?(Hash) && row.keys.sort == %w[capacity languages skills user_id]

      id = integer(row['user_id'], 1..2_147_483_647)
      raise Invalid if output.key?(id)

      output[id] = { capacity: integer(row['capacity'], 1..500), languages: labels(row['languages']), skills: labels(row['skills']) }
    end
    output
  end

  def waiting_ahead?(inbox)
    return @feed.older_in_queue?(inbox, @language) if @feed

    inbox.conversations.open.unassigned.where(account_id: ticket.account_id).reorder(:created_at, :id).pick(:id) != ticket.id
  end

  def candidate(inbox)
    ids = inbox.inbox_members.where(user_id: @agents.keys).order(:id).lock.pluck(:user_id)
    members = locked_members(ids)
    rank(ids, members)
  end

  def rank(ids, members)
    counts = ticket.account.conversations.open.where(assignee_id: ids).group(:assignee_id).count
    last = ticket.account.conversations.where(assignee_id: ids).group(:assignee_id).maximum(:updated_at)
    members.filter_map { |agent| score(agent, counts.fetch(agent.user_id, 0)) }
           .min_by { |item| [Rational(item[:open], item[:capacity]), last[item[:assignee_id]].to_i, item[:assignee_id]] }
  end

  def locked_members(ids)
    ticket.account.account_users.agent.online.where(user_id: ids).order(:id).lock.to_a
  end

  def score(agent, count)
    id = agent.user_id
    role = @agents.fetch(id)
    return unless role[:languages].include?(@language) && (@skills - role[:skills]).empty?
    return if count >= role[:capacity]
    return if agent.auto_offline? && !OnlineStatusTracker.get_presence(ticket.account_id, 'User', id)
    return unless OnlineStatusTracker.get_status(ticket.account_id, id) == 'online'

    { assignee_id: id, open: count, capacity: role[:capacity] }
  end
end
