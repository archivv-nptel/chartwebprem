class Chartwebprem::Batch4::F18E2eeVault
  include Chartwebprem::RuntimePrimitives

  FEATURE_ID = 'R21-F18'.freeze
  ENTITY_KEY = 'chartwebprem_security_audit_ledger_f18'.freeze
  CONTRACT_VERSION = 'contracts.auth.rebac.grpc.v1'.freeze
  EVENT_TYPE = 'com.meridian.r21.r08_zero_knowledge_e2ee_sensitive_vault_mode.v1'.freeze

  def initialize(repo:, account:, membership:)
    @repo = repo
    @account = account
    @guard = Chartwebprem::VaultGuard.new(account, membership)
    @actor = membership.user_id
    @signer = Chartwebprem::AuditSigner.new(current: Chartwebprem::CompositionRoot.signing_secret!,
                                            retired: Chartwebprem::CompositionRoot.retired_audit_keys!)
    @scope = { tenant_id: account.id, feature_id: FEATURE_ID }
    @package = Chartwebprem::VaultPackage.new(account.id, @actor)
  end

  def authorize!(permission)
    raise CircuitOpenError if Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new.degraded?(@account.id)
    raise CircuitOpenError unless Chartwebprem::RelationshipGuard.enabled?(@account)

    revision = Chartwebprem::StateRecord.uncached { @guard.authorize!(@account, permission) }
    raise CircuitOpenError unless revision.is_a?(String) && revision.present?
  rescue Chartwebprem::AuthzedClient::Unavailable
    raise CircuitOpenError
  end

  def list
    authorize!('read')
    records = Chartwebprem::StateRecord.uncached { @repo.list_states(**@scope, limit: 100) }
    records.map do |row|
      raise ConflictError unless @signer.valid?(digest(row[:payload]), row.dig(:payload, 'metadata_mac'))

      metadata(row)
    end
  end

  def get(id)
    authorize!('read')
    # A rotation on another connection can invalidate a cached receipt and epoch.
    Chartwebprem::StateRecord.uncached do
      row = @repo.find_state(**@scope, id: id)
      verify_stored!(row)
      metadata(row).merge(package: row.fetch(:payload).slice('ciphertext', 'attestation'))
    end
  end

  def create(input, key)
    with_write_access do
      data = @package.verify(input)
      raise ConflictError unless data['version'] == 1

      digest = Digest::SHA256.hexdigest([data['vault_id'], data['epoch'], data['sha256'], key].to_json)
      prior = @repo.replay_for(key, digest)
      next envelope(prior) if prior

      register(data, digest, key)
    end
  end

  def rotate(id, version, input)
    with_write_access do
      data = @package.verify(input)
      row = @repo.find_state(**@scope, id: id)
      advance_epoch!(row, version, data)
      current = row.fetch(:payload)
      payload = seal_metadata(data.merge('request_digest' => current.fetch('request_digest')))
      envelope(@repo.update_state(**@scope, id: id, expected_version: version, payload: payload))
    end
  end

  def erase(id, version)
    with_write_access do
      @repo.delete_state(**@scope, id: id, expected_version: version)
    end
  end

  private

  def with_write_access
    Chartwebprem::StateRecord.uncached do
      @account.with_lock do
        authorize!('write')
        yield
      end
    end
  end

  def advance_epoch!(row, version, data)
    verify_stored!(row)
    current = row.fetch(:payload)
    raise ConflictError unless row[:version] == version && data['version'] == version + 1
    raise ConflictError unless data['vault_id'] == current['vault_id'] && data['epoch'] > current['epoch'] && data['sha256'] != current['sha256']

    identity = Chartwebprem::VaultIdentity.lock.find_by!(tenant_id: @account.id, vault_id: data.fetch('vault_id'))
    raise ConflictError unless identity.key_version == current['epoch']

    identity.update!(key_version: data['epoch'])
  end

  def register(data, digest, key)
    # Retain a tombstone for the owner identity even after ciphertext is erased.
    Chartwebprem::VaultIdentity.create!(tenant_id: @account.id, vault_id: data.fetch('vault_id'), key_version: data.fetch('epoch'))
    payload = seal_metadata(data.merge('request_digest' => digest))
    row = @repo.create_state(**@scope, entity_key: ENTITY_KEY, actor_id: @actor, payload: payload, idempotency_key: key)
    envelope(row)
  rescue ActiveRecord::RecordNotUnique
    raise ConflictError
  end

  def seal_metadata(data)
    data.merge('metadata_mac' => @signer.sign(digest(data)))
  end

  def digest(data)
    material = [@account.id, data['vault_id'], data['version'], data['epoch'], data['sha256'], data['attestation']]
    Digest::SHA256.hexdigest(['R21-F18', *material, data['request_digest']].to_json)
  end

  def verify_stored!(row)
    data = row.fetch(:payload)
    raise ConflictError unless data['version'] == row[:version] && data['sha256'] == @package.checksum(data['ciphertext'])
    raise ConflictError unless @signer.valid?(digest(data), data['metadata_mac'])
    raise ConflictError unless Chartwebprem::VaultIdentity.exists?(tenant_id: @account.id, vault_id: data['vault_id'], key_version: data['epoch'])
  end

  def metadata(row)
    row.slice(:id, :version, :updated_at).merge(payload: row[:payload].slice('vault_id', 'epoch', 'sha256'))
  end

  def envelope(row)
    event = Chartwebprem::RuntimePrimitives.cloud_event(type: EVENT_TYPE, source: '/api/v2/chartwebprem/e2ee-vault', subject: row[:id],
                                                        tenant_id: @account.id, data: { version: row[:version] })
    event['id'] = "#{row[:id]}-#{row[:version]}"
    event['time'] = row[:updated_at].utc.iso8601
    { record: metadata(row), event: event, replayed: row.fetch(:replayed, false) }
  end
end
