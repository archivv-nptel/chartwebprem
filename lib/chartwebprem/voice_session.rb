class Chartwebprem::VoiceSession
  include Chartwebprem::RuntimePrimitives
  SERVICE = Chartwebprem::Batch2::F06VoiceEscalation
  FEATURE = SERVICE::FEATURE_ID
  LIVE = %w[awaiting_consent authorized ready].freeze
  TRANSITIONS = {
    'accept' => [%w[awaiting_consent], 'authorized'], 'decline' => [%w[awaiting_consent], 'declined'],
    'stop' => [LIVE, 'ended'], 'connected' => [%w[authorized], 'ready'], 'failed' => [%w[authorized ready], 'failed']
  }.freeze

  def initialize(member)
    @member = member
    @account = member.account
    @repo = Chartwebprem::Persistence::DomainRepository.new(account: @account, user: member.user, feature: FEATURE,
                                                            signing_secret: Chartwebprem::CompositionRoot.signing_secret!)
    @service = SERVICE.new(repo: @repo)
  end

  def request(ticket, mode, key)
    raise ValidationError unless SERVICE::ALLOWED_MODES.include?(mode)

    @account.with_lock do
      ticket.lock!
      check_participants!(ticket)
      digest = Digest::SHA256.hexdigest([@member.user_id, ticket.id, ticket.contact_inbox_id, mode].to_json)
      prior = @repo.replay_for(key, digest)
      next present(fetch(prior[:id])).merge(replayed: true) if prior

      raise ConflictError if current(ticket)

      create_request(ticket, mode, key, digest)
    end
  end

  def fetch(id)
    row = @service.get_session(tenant_id: @account.id, id: id)
    data = row.fetch(:payload)
    raise NotFoundError unless data['host'] == @member.user_id

    ticket = @account.conversations.find(data.fetch('conversation_id'))
    check_participants!(ticket)
    raise NotFoundError unless ticket.contact_inbox_id == data['visitor'] && ticket.contact_id == data['contact']

    row
  end

  def change(id, expected, event, provider_id = nil)
    @account.with_lock do
      row = fetch(id)
      data = row[:payload]
      raise ConflictError if expired?(data)

      from, target = TRANSITIONS.fetch(event) { raise ValidationError }
      next present(row) if replay?(row, event, expected, provider_id)
      raise ConflictError unless from.include?(data.fetch('phase'))

      check_room!(data, provider_id)

      changes = { 'phase' => target, 'last_event' => event }
      changes['room'] = provider_id if provider_id
      changes['expires_at'] = 30.minutes.from_now.to_i if event == 'connected'
      present(@service.transition(row, expected, changes))
    end
  end

  def present(row)
    data = row.fetch(:payload)
    phase = expired?(data) && LIVE.include?(data['phase']) ? 'expired' : data.fetch('phase')
    { id: row[:id], version: row[:version], mode: data['mode'], phase: phase, expires_at: data['expires_at'], checksum: data['audit_checksum'] }
  end

  def current(ticket)
    row = @repo.list_states(tenant_id: @account.id, feature_id: FEATURE, limit: 1,
                            filter: { 'conversation_id' => ticket.id.to_s, 'visitor' => ticket.contact_inbox_id }).first
    return unless row && LIVE.include?(row[:payload]['phase']) && !expired?(row[:payload])

    row
  end

  def join_link(id, role)
    data = fetch(id).fetch(:payload)
    raise ConflictError unless data['phase'] == 'ready' && !expired?(data)

    endpoint = ENV.fetch('CHARTWEBPREM_R27_ORIGIN', '')
    raise CircuitOpenError unless endpoint.match?(%r{\Ahttps://[a-z0-9-]+(?:\.[a-z0-9-]+)+\z})

    claim = [@account.id, id, role, data.fetch('room'), data.fetch('mode'), data.fetch('audit_checksum'), SecureRandom.hex(12)]
    token = Rails.application.message_verifier('r27-join').generate(claim, purpose: 'join', expires_in: 30.seconds)
    { url: "#{endpoint}/join##{CGI.escape(token)}" }
  end

  private

  def create_request(ticket, mode, key, digest)
    candidates = Chartwebprem::VoiceCandidates.new(ticket).ranked_inputs
    host = @member.user_id
    raise ForbiddenError unless candidates.any? { |candidate| candidate[:agent_id] == host && candidate[:active_calls] < 5 }

    binding = { 'request_digest' => digest, 'host' => host, 'visitor' => ticket.contact_inbox_id,
                'contact' => ticket.contact_id, 'expires_at' => 5.minutes.from_now.to_i }
    result = @service.create_session(tenant_id: @account.id, actor_id: host, mode: mode, conversation_id: ticket.id,
                                     candidates: candidates, allowed_bitmap: candidates.pluck(:agent_id), idempotency_key: key, binding: binding)
    present(result.fetch(:record)).merge(replayed: false)
  end

  def check_room!(data, provider_id)
    raise ConflictError if data['room'] && provider_id && provider_id != data['room']
  end

  def check_participants!(ticket)
    raise NotFoundError unless ticket.account_id == @account.id && ticket.open?

    check_identity!(ticket)
    raise ForbiddenError unless Chartwebprem::VoiceCandidates.new(ticket).authorized.include?(@member.user_id)
  end

  def check_identity!(ticket)
    raise ForbiddenError unless ticket.inbox.web_widget? && ticket.contact_inbox.hmac_verified?
    raise ForbiddenError unless ticket.contact_inbox.contact_id == ticket.contact_id && ticket.contact_inbox.inbox_id == ticket.inbox_id
  end

  def expired?(data)
    data.fetch('expires_at') <= Time.current.to_i
  end

  def replay?(row, event, expected, provider_id)
    data = row[:payload]
    row[:version] == expected + 1 && data['last_event'] == event && (!provider_id || data['room'] == provider_id)
  end
end
