# Use the same account lock as the signed decision ledger. Superseded schedules
# can remain in Sidekiq, but they cannot produce another escalation.
class Chartwebprem::SlaWatch
  include Chartwebprem::RuntimePrimitives
  FEATURE = 'R21-F04'.freeze
  EVENT = 'sla_deadline'.freeze
  WINDOWS = %w[first_response_minutes resolution_minutes].freeze

  def self.pending
    Chartwebprem::OutboxEvent.where(feature_id: FEATURE, event_type: EVENT, status: 'scheduled')
  end

  def initialize(account, user)
    @account = account
    @user = user
    @repo = Chartwebprem::Persistence::DomainRepository.new(account: account, user: user, feature: FEATURE,
                                                            signing_secret: Chartwebprem::CompositionRoot.signing_secret!)
  end

  def schedule(conversation, policy_id, version, key)
    @account.with_lock do
      ticket = @account.conversations.lock.find(conversation.id)
      policy = load_policy(policy_id, version)
      raise ConflictError if ticket.resolved?

      receipt = @repo.create_state(tenant_id: @account.id, actor_id: @user.id, feature_id: FEATURE, entity_key: "watch-#{ticket.id}",
                                   payload: { conversation: ticket.id, policy: policy_id, revision: version, record_type: 'sla_watch' },
                                   idempotency_key: key)
      replace(ticket, receipt[:id], policy) unless receipt[:replayed]
      receipt
    end
  end

  def fire(event)
    data = event.payload
    raise ConflictError unless Chartwebprem::SlaCallback.digest(data) == event.payload_sha256

    ticket = @account.conversations.find(data.fetch('conversation'))
    load_policy(data.fetch('policy'), data.fetch('revision'))
    return cancel(event) unless outstanding?(ticket, data)

    evaluate(ticket, event)
  rescue ConflictError, NotFoundError, ActiveRecord::RecordNotFound, Pundit::NotAuthorizedError
    cancel(event)
  end

  private

  def load_policy(id, revision)
    row = @repo.find_state(tenant_id: @account.id, feature_id: FEATURE, id: id)
    raise ConflictError unless row[:version] == revision && row[:payload]['record_type'] == 'sla_policy'

    row
  end

  def replace(ticket, receipt_id, policy)
    self.class.pending.where(tenant_id: @account.id).where('payload @> ?::jsonb', { conversation: ticket.id }.to_json).find_each do |old|
      old.update!(status: 'cancelled')
    end
    WINDOWS.each do |window|
      due = ticket.created_at + policy[:payload].fetch(window).minutes
      data = { 'conversation' => ticket.id, 'policy' => policy[:id], 'revision' => policy[:version], 'actor' => @user.id,
               'window' => window, 'due' => due.to_i + 1, 'watch' => receipt_id }
      next unless outstanding?(ticket, data)

      Chartwebprem::OutboxEvent.create!(tenant_id: @account.id, feature_id: FEATURE, event_type: EVENT,
                                        status: 'scheduled', payload: data, payload_sha256: Chartwebprem::SlaCallback.digest(data))
    end
  end

  def outstanding?(ticket, data)
    !ticket.resolved? && (data['window'] != 'first_response_minutes' || ticket.first_reply_created_at.nil?)
  end

  def evaluate(ticket, event)
    data = event.payload
    service = Chartwebprem::Batch1::F04SlaRouting.new(repository: @repo, primary_evaluator: Chartwebprem::SlaEvaluator.new(@account))
    args = decision_inputs(ticket, data)
    service.evaluate_escalation(tenant_id: @account.id.to_s, actor_id: @user.id, params: args, idempotency_key: "watch-#{event.id}") do
      finish(ticket, event)
    end
  end

  def decision_inputs(ticket, data)
    message = ticket.messages.incoming.where(account_id: @account.id, private: false).order(created_at: :desc).first
    now = [Time.at(data.fetch('due')).utc, ticket.first_reply_created_at].compact.max
    { policy_id: data.fetch('policy'), conversation_id: ticket.display_id, policy_revision: data.fetch('revision'),
      source_text: message&.content.presence&.first(4000) || data.fetch('window'), created_at: ticket.created_at.iso8601(6),
      evaluated_at: now.iso8601(6), first_responded_at: ticket.first_reply_created_at&.iso8601(6) }
  end

  def finish(ticket, event)
    @account.lock!
    ticket.lock!
    event.lock!
    raise ConflictError unless event.status == 'scheduled' && outstanding?(ticket, event.payload)

    load_policy(event.payload.fetch('policy'), event.payload.fetch('revision'))
    event.update!(status: 'fired')
  end

  def cancel(event)
    event.with_lock { event.update!(status: 'cancelled') if event.status == 'scheduled' }
  end
end
