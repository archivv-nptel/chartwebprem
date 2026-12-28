class Chartwebprem::Persistence::DomainRepository
  include Chartwebprem::RuntimePrimitives

  def initialize(account:, user:, feature:, signing_secret:)
    @account = account
    @actor = user.id
    @feature = feature
    @scope = { tenant_id: account.id, feature_id: "operations.#{feature}" }
    @store = Chartwebprem::Persistence::ActiveRecordRepository.new(**@scope, actor_id: @actor, signing_secret: signing_secret,
                                                                             retired_keys: Chartwebprem::CompositionRoot.retired_audit_keys!)
  end

  def create_state(tenant_id:, actor_id:, feature_id:, entity_key:, **attributes)
    authorize!(tenant_id, feature_id, actor_id)
    key = attributes.fetch(:idempotency_key) || SecureRandom.uuid
    raise ValidationError unless key.is_a?(String) && key.match?(/\A[!-~]{1,128}\z/)

    entity = "#{entity_key}.#{Digest::SHA256.hexdigest(key)}"
    row, status = @store.create_state(entity_key: entity, payload: attributes.fetch(:payload), idempotency_key: key)
    serialize(row).merge(replayed: status == :ok)
  end

  def list_states(tenant_id:, feature_id:, limit:, filter: {})
    return [] unless scope?(tenant_id, feature_id)

    authorize!(tenant_id, feature_id)
    raise ValidationError unless limit.between?(1, 100)

    rows = Chartwebprem::StateRecord.where(@scope)
    rows = rows.where('payload @> ?::jsonb', filter.to_json) if filter.present?
    rows.order(created_at: :desc, id: :desc).limit(limit).map { |row| serialize(row) }
  end

  def find_state(tenant_id:, feature_id:, id:)
    authorize!(tenant_id, feature_id)
    serialize(@store.find_state(id))
  rescue ActiveRecord::RecordNotFound
    raise NotFoundError
  end

  def update_state(tenant_id:, feature_id:, id:, expected_version:, **changes)
    authorize!(tenant_id, feature_id)
    raise ValidationError unless expected_version.is_a?(Integer) && expected_version.positive?

    row = @store.update_state(id: id, expected_version: expected_version, payload: changes.fetch(:payload),
                              status: changes[:status] || @store.find_state(id).status)
    serialize(row)
  rescue ActiveRecord::RecordNotFound
    raise NotFoundError
  end

  def delete_state(tenant_id:, feature_id:, id:, expected_version: nil)
    authorize!(tenant_id, feature_id)
    @store.delete_state(id: id, expected_version: expected_version || @store.find_state(id).version)
    true
  rescue ActiveRecord::RecordNotFound
    raise NotFoundError
  end

  def check_actor!(tenant, actor)
    authorize!(tenant, @feature, actor)
  end

  def replay_for(key, fingerprint)
    return unless key

    authorize!(@account.id, @feature)
    prior = Chartwebprem::IdempotencyRecord.where(@scope).find_by(idempotency_key: key)
    return unless prior

    row = Chartwebprem::StateRecord.where(@scope).find_by(id: prior.state_id)
    raise ConflictError unless row && row.created_by == @actor.to_s && row.payload['request_digest'] == fingerprint

    serialize(row).merge(replayed: true)
  end

  def changes_after(sequence)
    authorize!(@account.id, @feature)
    Chartwebprem::AuditChainEntry.where(@scope).where('sequence > ?', sequence).order(:sequence).limit(50).to_a
  end

  def audit_status(tenant_id, feature_id)
    authorize!(tenant_id, feature_id)
    { valid: true, head_hash: @store.verify_audit!, checked: Chartwebprem::AuditChainEntry.where(@scope).count }
  rescue ConflictError
    { valid: false, reason: 'entry_hash_mismatch' }
  end

  def total_usage(tenant_id:, feature_id:)
    authorize!(tenant_id, feature_id)
    @store.total_usage
  end

  private

  def scope?(tenant, feature)
    tenant.to_s == @account.id.to_s && feature == @feature
  end

  def authorize!(tenant, feature, actor = @actor)
    raise NotFoundError unless scope?(tenant, feature) && actor.to_s == @actor.to_s
    raise Pundit::NotAuthorizedError unless @account.active? && @account.account_users.administrator.exists?(user_id: @actor)
  end

  def serialize(row)
    row.attributes.symbolize_keys.merge(feature_id: @feature, entity_key: row.entity_key.split('.').first)
  end
end
