class Chartwebprem::VoiceProvider
  include Chartwebprem::RuntimePrimitives
  FEATURE = Chartwebprem::VoiceSession::FEATURE

  def initialize(member, repo)
    @member = member
    @account = member.account
    @repo = repo
  end

  def roster(attrs, key)
    machine!('CHARTWEBPREM_R22_PUBLISHER_ID')
    inbox = @account.inboxes.find(integer!(attrs.fetch('inbox_id')))
    ids = attrs.fetch('eligible')
    validate_ids!(ids, inbox)
    timestamp = attrs.fetch('observed_at')
    raise ValidationError unless timestamp.is_a?(Integer) && timestamp.between?(30.seconds.ago.to_i, Time.current.to_i)

    @account.with_lock do
      persist_roster(inbox.id, ids, timestamp, key)
    end
  end

  def page(cursor)
    machine!('CHARTWEBPREM_R27_PROVIDER_ID')
    scope = Chartwebprem::StateRecord.where(tenant_id: @account.id, feature_id: "operations.#{FEATURE}")
                                     .where("payload->>'phase' IN ('authorized','ready')")
                                     .where("(payload->>'expires_at')::bigint > ?", Time.current.to_i)
    scope = scope.where('(created_at, id) < (?, ?)', *decode(cursor)) if cursor
    rows = scope.order(created_at: :desc, id: :desc).limit(51).to_a
    { sessions: rows.first(50).filter_map { |row| view(row.id) }, next_cursor: (encode(rows[49]) if rows.size > 50) }
  end

  def callback(id, version, event, room)
    machine!('CHARTWEBPREM_R27_PROVIDER_ID')
    raise ValidationError unless %w[connected failed stop].include?(event) && room.is_a?(String) && room.match?(/\A[a-zA-Z0-9_-]{1,100}\z/)

    session_for(id).change(id, version, event, room)
  end

  def exchange(token)
    machine!('CHARTWEBPREM_R27_PROVIDER_ID')
    claim = Rails.application.message_verifier('r27-join').verified(token, purpose: 'join')
    raise ForbiddenError unless claim && claim.first == @account.id

    _, id, role, room, mode, checksum = claim
    @account.with_lock do
      session = session_for(id)
      row = session.fetch(id)
      raise ForbiddenError unless session.present(row)[:phase] == 'ready' && row[:payload]['audit_checksum'] == checksum

      consume!(id, token)
      { session_id: id, room: room, mode: mode, role: role, expires_at: row[:payload]['expires_at'] }
    end
  end

  private

  def consume!(id, token)
    result = @repo.create_state(tenant_id: @account.id, actor_id: @member.user_id, feature_id: FEATURE, entity_key: 'join',
                                payload: { 'redeemed' => id }, idempotency_key: "redeem-#{Digest::SHA256.hexdigest(token)}")
    raise ConflictError if result[:replayed]
  end

  def machine!(name)
    raise ForbiddenError unless @member.user_id.to_s == ENV[name]
  end

  def integer!(id)
    raise ValidationError unless id.is_a?(Integer) && id.between?(1, 2_147_483_647)

    id
  end

  def validate_ids!(ids, inbox)
    raise ValidationError unless ids.is_a?(Array) && ids.size <= Chartwebprem::VoiceCandidates::MAX && ids.uniq == ids

    ids.each { |id| integer!(id) }
    raise NotFoundError unless inbox.members.where(id: ids).count == ids.size
  end

  def persist_roster(id, ids, timestamp, key)
    previous = @repo.list_states(tenant_id: @account.id, feature_id: FEATURE, limit: 1, filter: { 'roster' => id }).first
    payload = { 'roster' => id, 'eligible' => ids.sort, 'observed_at' => timestamp }
    if previous && previous[:payload]['observed_at'] >= timestamp
      raise ConflictError unless payload == previous[:payload]

      return { id: previous[:id], replayed: true }
    end
    @repo.create_state(tenant_id: @account.id, actor_id: @member.user_id, feature_id: FEATURE,
                       entity_key: 'roster', payload: payload, idempotency_key: key).slice(:id, :replayed)
  end

  def session_for(id)
    row = @repo.find_state(tenant_id: @account.id, feature_id: FEATURE, id: id)
    member = @account.account_users.administrator.find_by!(user_id: row[:created_by])
    Chartwebprem::VoiceSession.new(member)
  end

  def view(id)
    session = session_for(id)
    session.present(session.fetch(id))
  rescue ForbiddenError, ActiveRecord::RecordNotFound, NotFoundError
    nil
  end

  def cursor_verifier
    Rails.application.message_verifier('voice-page')
  end

  def encode(row)
    token = cursor_verifier.generate([row.created_at.iso8601(6), row.id], purpose: @account.id.to_s, expires_in: 5.minutes)
    Base64.urlsafe_encode64(token, padding: false)
  end

  def decode(cursor)
    raise ValidationError unless cursor.match?(/\A[0-9A-Za-z_-]{1,1024}\z/)

    cursor_verifier.verified(Base64.urlsafe_decode64(cursor), purpose: @account.id.to_s) || raise(ValidationError)
  rescue ArgumentError
    raise ValidationError
  end
end
