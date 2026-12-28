require 'active_support/core_ext/digest/uuid'

# A single durable invitation per conversation. The conversation lock also
# serializes a visitor's choice with the transition to resolved.
class Chartwebprem::SurveyInvitation
  include Chartwebprem::RuntimePrimitives
  SERVICE = Chartwebprem::Batch2::F07CsatNpsHandoff
  FEATURE = SERVICE::FEATURE_ID
  EVENT = SERVICE::EVENT_TYPE

  def self.events
    Chartwebprem::OutboxEvent.where(feature_id: FEATURE, event_type: EVENT)
  end

  def self.enabled?(tenant)
    ENV.fetch('CHARTWEBPREM_R22_SURVEY_ACCOUNTS', '').split(',').include?(tenant.to_s)
  end

  def self.digest(payload)
    Chartwebprem::RuntimePrimitives.hmac_sha256(Chartwebprem::CompositionRoot.signing_secret!, payload.sort.to_json)
  end

  def initialize(ticket)
    @ticket = ticket
  end

  def event
    self.class.events.find_by(tenant_id: @ticket.account_id, id: invitation_id)
  end

  def choose!(type, accepted, key)
    raise ValidationError unless SERVICE::VALID_SURVEY_TYPES.include?(type) && [true, false].include?(accepted)
    raise ValidationError unless key.is_a?(String) && key.match?(/\A[!-~]{1,128}\z/)

    @ticket.with_lock do
      raise ForbiddenError unless eligible?

      old = event
      next change(old, type, accepted, key) if old

      create(type, accepted, key)
    end
  end

  def resolution_changed
    old = event
    return unless old

    old.with_lock do
      if @ticket.resolved? && old.status == 'consented'
        old.update!(status: initial_delivery(old))
      elsif !@ticket.resolved? && %w[pending sending].include?(old.status)
        old.update!(status: 'cancelled')
      end
    end
  end

  def deliverable?(row)
    @ticket.resolved? && eligible? && owned?(row) && row.payload['consented'] &&
      row.payload['destination'] == Chartwebprem::SurveyPublisher.destination
  end

  def owned?(row)
    row.payload_sha256 == self.class.digest(row.payload) && row.payload['ticket'] == @ticket.id &&
      row.payload['visitor'] == @ticket.contact_inbox_id && row.payload['contact'] == @ticket.contact_id
  end

  def details(row)
    raise NotFoundError unless row && owned?(row)

    { id: row.id, status: row.status, survey_type: row.payload['survey_type'], attempts: row.attempts }
  end

  private

  def invitation_id
    Digest::UUID.uuid_v5(Digest::UUID::URL_NAMESPACE, "urn:chartwebprem:r22:survey:#{@ticket.account_id}:#{@ticket.id}")
  end

  def initial_delivery(row)
    eligible? && owned?(row) ? 'pending' : 'cancelled'
  end

  def eligible?
    return false unless self.class.enabled?(@ticket.account_id) && @ticket.account.active?
    return false if @ticket.inbox.csat_survey_enabled? || @ticket.contact.blocked?

    valid_visitor? && !@ticket.messages.exists?(content_type: :input_csat)
  end

  def valid_visitor?
    link = @ticket.contact_inbox
    @ticket.inbox.web_widget? && link&.hmac_verified? && link.inbox_id == @ticket.inbox_id && link.contact_id == @ticket.contact_id
  end

  def create(type, accepted, key)
    payload = { 'contact' => @ticket.contact_id, 'visitor' => @ticket.contact_inbox_id, 'ticket' => @ticket.id,
                'consented' => accepted, 'survey_type' => type, 'request' => Digest::SHA256.hexdigest(key),
                'destination' => Chartwebprem::SurveyPublisher.destination }
    status = @ticket.resolved? ? 'pending' : 'consented'
    row = self.class.events.create!(id: invitation_id, tenant_id: @ticket.account_id, status: accepted ? status : 'declined',
                                    payload: payload, payload_sha256: self.class.digest(payload))
    details(row).merge(replayed: false)
  end

  def change(row, type, accepted, key)
    row.with_lock do
      raise ConflictError unless owned?(row) && row.payload['survey_type'] == type

      fingerprint = Digest::SHA256.hexdigest(key)
      if row.payload['request'] == fingerprint
        raise ConflictError unless row.payload['consented'] == accepted

        next details(row).merge(replayed: true)
      end
      raise ConflictError if accepted || %w[consented pending].exclude?(row.status)

      data = row.payload.merge('request' => fingerprint, 'consented' => false)
      row.update!(status: 'withdrawn', payload: data, payload_sha256: self.class.digest(data))
      details(row).merge(replayed: false)
    end
  end
end
