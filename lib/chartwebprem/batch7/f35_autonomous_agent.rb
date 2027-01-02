# frozen_string_literal: true

class Chartwebprem::Batch7::F35AutonomousAgent
  include Chartwebprem::RuntimePrimitives

  FEATURE_ID = 'R21-F35'
  ENTITY = 'chartwebprem_autonomous_agent_runs_f35'
  EVENT = 'com.meridian.r21.self_optimizing_autonomous_domain_agent_v2.v1'
  PLANS = { 'review' => %w[inspect], 'handoff' => %w[inspect private_note] }.freeze

  def initialize(repo:, account:, user:)
    @repo = repo
    @account = account
    @user = user
    @scope = { tenant_id: account.id, feature_id: FEATURE_ID }
  end

  def index
    rows = @repo.list_states(**@scope, limit: 50, filter: { owner: @user.id.to_s })
    { items: rows.map { |row| present(row) }, actor_id: @user.id }
  end

  def create(input, key)
    steps = PLANS[input['goal']]
    raise ValidationError unless steps

    ticket = conversation(input.fetch('conversation_id'))
    digest = Digest::SHA256.hexdigest([ticket.id, steps, @user.id].to_json)
    @account.with_lock do
      prior = @repo.replay_for(key, digest)
      next present(prior).merge(replayed: true) if prior

      data = input.merge('steps' => steps, 'owner' => @user.id.to_s, 'ticket' => ticket.id, 'cursor' => 0,
                         'stage' => 'planned', 'request_digest' => digest)
      row = @repo.create_state(**@scope, actor_id: @user.id, entity_key: ENTITY, payload: data, idempotency_key: key)
      present(row).merge(replayed: false)
    end
  end

  def advance(id, version, action)
    @account.with_lock do
      row = owned(id, version)
      data = row[:payload]
      ticket = conversation(data.fetch('conversation_id'))
      raise NotFoundError unless data['ticket'] == ticket.id

      ticket.with_lock do
        change = transition(action, data, ticket)
        present(@repo.update_state(**@scope, id: id, expected_version: version, payload: data.merge(change)))
      end
    end
  end

  def remove(id, version)
    @account.with_lock do
      row = owned(id, version)
      raise ConflictError if row[:payload]['stage'] == 'completed'

      @repo.delete_state(**@scope, id: id, expected_version: version)
    end
  end

  private

  def transition(action, data, ticket)
    case action
    when 'approve'
      raise ConflictError unless data['stage'] == 'planned'

      { 'stage' => 'approved', 'approved_by' => @user.id }
    when 'step'
      raise ConflictError unless data['stage'] == 'approved' && data['approved_by'] == @user.id

      execute(data, ticket)
    else
      raise ValidationError
    end
  end

  def execute(data, ticket)
    steps = PLANS.fetch(data['goal'])
    index = data.fetch('cursor')
    tool = steps.fetch(index)
    raise CircuitOpenError unless ENV.fetch('CHARTWEBPREM_AGENT_TOOLS', '').split(',').include?(tool)
    raise CircuitOpenError if TenantDegradedRegistry.new.degraded?(@account.id)

    result = tool == 'inspect' ? inspect_thread(ticket) : note(ticket, data)
    done = index + 1 == steps.length
    result.merge('stage' => done ? 'completed' : 'approved', 'cursor' => index + 1, 'confirmed_units' => done ? 1 : 0)
  end

  def inspect_thread(ticket)
    messages = ticket.messages.where(private: false, message_type: %i[incoming outgoing])
    { 'message_count' => messages.count, 'last_message_id' => messages.maximum(:id), 'observed_status' => ticket.status }
  end

  def note(ticket, data)
    observation = inspect_thread(ticket)
    raise ConflictError unless data.slice(*observation.keys) == observation

    content = "Handoff for ##{ticket.display_id}: #{ticket.status}, #{observation['message_count']} public messages."
    input = ActionController::Parameters.new(content: content, message_type: 'outgoing', private: true)
    message = Messages::MessageBuilder.new(@user, ticket, input).perform
    raise ConflictError unless message.persisted? && message.private?

    { 'note_id' => message.id }
  end

  def owned(id, version)
    row = @repo.find_state(**@scope, id: id)
    raise NotFoundError unless row[:created_by] == @user.id.to_s
    raise ConflictError unless row[:version] == version

    row
  end

  def conversation(number)
    raise ValidationError unless number.is_a?(Integer) && number.positive?

    @repo.check_actor!(@account.id, @user.id)
    ticket = @account.conversations.find_by(display_id: number)
    context = { account: @account, user: @user, account_user: @account.account_users.find_by(user_id: @user.id) }
    raise NotFoundError unless ticket && ConversationPolicy.new(context, ticket).show?

    ticket
  end

  def present(row)
    event = { specversion: '1.0', type: EVENT, source: "/accounts/#{@account.id}/runs", id: "#{row[:id]}:#{row[:version]}" }
    row.slice(:id, :version).merge(row[:payload].except('owner', 'ticket', 'request_digest')).merge(event: event, contract: 'internal.core.v1')
  end
end
