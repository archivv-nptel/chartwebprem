class Chartwebprem::RelationshipInvalidationJob < ApplicationJob
  queue_as :medium
  SERVICE = Chartwebprem::Batch2::F09RebacTenantIsolation
  GUARD = Chartwebprem::RelationshipGuard

  def self.events
    Chartwebprem::OutboxEvent.where(feature_id: SERVICE::FEATURE_ID, event_type: SERVICE::EVENT_TYPE)
  end

  def self.publisher?(user)
    user.to_s == ENV['CHARTWEBPREM_AUTHZED_PUBLISHER_ID']
  end

  def self.record(repo, principal, token, key)
    data = { 'actor' => principal.fetch(:actor_id), 'token_digest' => Digest::SHA256.hexdigest(token) }
    digest = Chartwebprem::RuntimePrimitives.sha256_hex(data)
    payload = { 'record_kind' => 'invalidation', 'invalidation' => data, 'payload_sha256' => digest }
    row = Account.transaction do
      record = repo.create_state(**principal, feature_id: SERVICE::FEATURE_ID, entity_key: 'relationship_change', payload: payload,
                                              idempotency_key: key)
      events.create!(id: record[:id], tenant_id: principal.fetch(:tenant_id), payload: data, payload_sha256: digest) unless record[:replayed]
      record
    end
    perform_later(row[:id]) unless row[:replayed]
    row
  end

  def self.enqueue_pending(tenant = nil)
    rows = events.where(status: 'pending')
    rows = rows.where(tenant_id: tenant) if tenant
    ids = rows.order(:created_at).limit(100).pluck(:id)
    ids.each { |id| perform_later(id) }
    ids.size
  end

  def perform(id = nil)
    return self.class.enqueue_pending unless id

    row = self.class.events.find_by(id: id)
    return unless row&.status == 'pending'

    authorize!(row)
    row.with_lock do
      next unless row.status == 'pending'

      Redis::Alfred.setex(GUARD.revision_key(row.tenant_id), row.id, 120)
      row.update!(status: 'delivered', attempts: row.attempts + 1)
    end
  rescue Chartwebprem::RuntimePrimitives::ForbiddenError
    row.with_lock { row.update!(status: 'cancelled') if row.status == 'pending' }
  end

  private

  def authorize!(row)
    account = Account.find(row.tenant_id)
    user = row.payload['actor']
    valid = row.payload_sha256 == Chartwebprem::RuntimePrimitives.sha256_hex(row.payload.sort.to_h)
    raise Chartwebprem::RuntimePrimitives::ForbiddenError unless valid && self.class.publisher?(user) && GUARD.enabled?(account)

    member = account.account_users.administrator.find_by(user_id: user)
    GUARD.new(account, member).authorize!(account, 'write')
  end
end
