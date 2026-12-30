class Chartwebprem::Batch4::F17StoragePartitions
  include Chartwebprem::RuntimePrimitives
  FEATURE_ID = 'R21-F17'.freeze
  CONTRACT_VERSION = 'internal.core.v1'.freeze
  ENTITY_KEY = 'chartwebprem_storage_partition_catalog_f17'.freeze
  EVENT_TYPE = 'com.meridian.r21.postgres_object_store_partitioning_backup.v1'.freeze
  FIELDS = %w[id portal_id account_id locale slug name description icon position parent_category_id associated_category_id].freeze

  def initialize(repo:, account:, actor_id:, objects: Chartwebprem::BackupObject.new(account.id))
    @account = account
    @actor = actor_id
    @repo = repo
    @scope = { tenant_id: account.id, feature_id: FEATURE_ID }
    @objects = objects
  end

  def list
    @repo.list_states(**@scope, limit: 100).map { |row| metadata(row) }
  end

  def get(id)
    row = @repo.find_state(**@scope, id: id)
    data = row[:payload]
    require_partition!(data.fetch('snapshot'))
    rows = archive.read(data.fetch('snapshot'))
    metadata(row).merge(archive_matches: matches?(data, rows))
  end

  def capture(days, key)
    raise ValidationError unless days.is_a?(Integer) && days.between?(7, 3650)

    available!
    fingerprint = Digest::SHA256.hexdigest(['categories', days].to_json)
    prior = @repo.replay_for(key, fingerprint)
    return envelope(prior) if prior

    rows = categories
    plan = manifest(rows, days, fingerprint)
    require_partition!(plan.fetch('snapshot'))
    cleanup.schedule(plan.fetch('snapshot'), 1.hour.from_now)
    plan['object_sha256'] = @objects.upload(plan.fetch('snapshot'), rows)
    persist(plan, rows, key)
  end

  def restore(id, version)
    available!
    data = @repo.find_state(**@scope, id: id).fetch(:payload)
    snapshot = data.fetch('snapshot')
    require_partition!(snapshot)
    rows = @objects.download(snapshot, data.fetch('object_sha256'))
    raise ConflictError unless matches?(data, rows)

    @account.with_lock do
      row = @repo.find_state(**@scope, id: id)
      raise ConflictError unless row[:version] == version && row[:payload] == data

      archive.restore(snapshot, rows)
      payload = data.merge('restored_at' => Time.current.utc.iso8601)
      envelope(@repo.update_state(**@scope, id: id, expected_version: version, payload: payload))
    end
  end

  def expire(id, version)
    available!
    @account.with_lock do
      row = @repo.find_state(**@scope, id: id)
      raise ConflictError unless row[:version] == version && row.dig(:payload, 'retain_until') <= Time.current.to_i

      snapshot = row.dig(:payload, 'snapshot')
      require_partition!(snapshot)
      @repo.delete_state(**@scope, id: id, expected_version: version)
      archive.clear(snapshot)
      cleanup.schedule(snapshot, Time.current)
    end
  end

  private

  def require_partition!(snapshot)
    raise CircuitOpenError unless archive.provisioned?(Date.iso8601(snapshot.fetch('captured_on')))
  end

  def cleanup
    Chartwebprem::ArchiveCleanup.new(Chartwebprem::StateRecord.connection)
  end

  def archive
    Chartwebprem::StorageArchive.new(Chartwebprem::StateRecord.connection)
  end

  def available!
    @repo.check_actor!(@account.id, @actor)
    raise CircuitOpenError if Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new.degraded?(@account.id)
    raise CircuitOpenError unless Chartwebprem::StateRecord.connection.data_source_exists?('cw_archive.category_rows')
  end

  def categories
    rows = Category.where(account_id: @account.id, portal_id: Portal.where(account_id: @account.id).select(:id))
                   .select(*FIELDS).order(:id).limit(Chartwebprem::StorageArchive::MAX_ROWS + 1).map { |row| row.attributes.slice(*FIELDS) }
    raise ValidationError if rows.size > Chartwebprem::StorageArchive::MAX_ROWS

    rows
  end

  def matches?(data, rows)
    rows.is_a?(Array) && rows.size == data['count'] && rows.all? { |item| item['account_id'] == @account.id } &&
      row_digest(rows) == data['rows_sha256']
  end

  def row_digest(rows)
    Digest::SHA256.hexdigest(rows.map { |item| item.sort.to_h }.to_json)
  end

  def manifest(rows, days, fingerprint)
    now = Time.current.utc
    snapshot = { 'tenant_id' => @account.id, 'snapshot_id' => SecureRandom.uuid, 'captured_on' => now.to_date.iso8601 }
    { 'snapshot' => snapshot, 'captured_at' => now.iso8601(6), 'retain_until' => (now + days.days).to_i, 'count' => rows.size,
      'rows_sha256' => row_digest(rows), 'request_digest' => fingerprint }
  end

  def persist(plan, rows, key)
    @account.with_lock do
      prior = @repo.replay_for(key, plan.fetch('request_digest'))
      next envelope(prior) if prior

      snapshot = plan.fetch('snapshot')
      cleanup.cancel(snapshot)
      archive.insert(snapshot, rows)
      raise ConflictError unless matches?(plan, archive.read(snapshot))

      record = @repo.create_state(**@scope, actor_id: @actor, entity_key: ENTITY_KEY, payload: plan, idempotency_key: key)
      envelope(record)
    end
  end

  def metadata(row)
    row.slice(:id, :version, :updated_at).merge(payload: row[:payload].except('request_digest'))
  end

  def envelope(row)
    event = Chartwebprem::RuntimePrimitives.cloud_event(type: EVENT_TYPE, source: '/api/v2/chartwebprem/storage-partitions', subject: row[:id],
                                                        tenant_id: @account.id, data: row[:payload].slice('count', 'rows_sha256'))
    event['id'] = "#{row[:id]}-#{row[:version]}"
    event['time'] = row[:updated_at].utc.iso8601
    { contract_version: CONTRACT_VERSION, record: metadata(row), event: event, replayed: row.fetch(:replayed, false) }
  end
end
