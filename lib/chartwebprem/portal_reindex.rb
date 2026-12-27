# Withdrawal is a portal-wide replacement. Downstream consumers must discard
# stale paths, even if the old domain or an article no longer resolves.
class Chartwebprem::PortalReindex
  FEATURE = 'R21-F68'.freeze
  TYPE = 'com.meridian.r21.help_center.replace.v1'.freeze
  DESTINATIONS = %w[R24 R05].freeze

  def self.content_changed(record)
    tenant = record.account_id
    ids = record.is_a?(Portal) ? [record.id] : [record.portal_id, record.portal_id_before_last_save].compact.uniq
    ids.each do |id|
      state = Chartwebprem::StateRecord.find_by(tenant_id: tenant, feature_id: FEATURE, entity_key: "portal.#{id}", status: 'active')
      publish(tenant, id) if state&.payload == { 'publish' => true }
    end
  end

  def self.setting_changed(state)
    return unless state.feature_id == FEATURE && state.entity_key.match?(/\Aportal\.[1-9]\d{0,17}\z/)

    id = state.entity_key.split('.').last.to_i
    publish(state.tenant_id, id) if Portal.exists?(account_id: state.tenant_id, id: id)
  end

  def self.publish(tenant, id)
    DESTINATIONS.each do |destination|
      payload = { 'portal_id' => id, 'destination' => destination }
      Chartwebprem::OutboxEvent.create!(tenant_id: tenant, feature_id: FEATURE, event_type: TYPE,
                                        payload: payload, payload_sha256: Digest::SHA256.hexdigest(payload.to_json))
    end
  end

  def initialize(account, destination)
    @account = account
    @events = Chartwebprem::OutboxEvent.where(tenant_id: account.id, feature_id: FEATURE, event_type: TYPE)
                                       .where("payload->>'destination' = ?", destination)
  end

  def pending
    @events.where(status: 'pending').order(:created_at, :id).limit(50).map do |event|
      id = event.payload.fetch('portal_id')
      portal = @account.portals.active.find_by(id: id)
      visible = portal && Chartwebprem::Batch14::F68GeoHelpCenter.new(portal).published?
      { id: event.id, portal_id: id, action: visible ? 'replace' : 'withdraw', slug: visible ? portal.slug : nil }
    end
  end

  def acknowledge(id)
    event = @events.find(id)
    event.with_lock do
      event.update!(status: 'acknowledged', attempts: event.attempts + 1) if event.status == 'pending'
      { id: event.id, status: event.status, acknowledged_at: event.updated_at.utc.iso8601(6) }
    end
  end
end
