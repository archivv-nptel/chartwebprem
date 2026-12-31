class Chartwebprem::RenderReportJob < ApplicationJob
  queue_as :scheduled_jobs
  SERVICE = Chartwebprem::Batch5::F24PdfExport
  FEATURE = "operations.#{SERVICE::FEATURE_ID}".freeze

  def perform(tenant = nil, id = nil)
    return dispatch unless tenant && id

    row = Chartwebprem::StateRecord.find_by(tenant_id: tenant, id: id, feature_id: FEATURE)
    return unless renderable?(row)

    bytes = Chartwebprem::PdfRenderer.new.render(row)
    return expire(row) if expired?(row) || !authorized?(row)

    complete(row, bytes)
  rescue Chartwebprem::RuntimePrimitives::ConflictError
    # Another delivery committed this exact receipt first.
    nil
  end

  private

  def renderable?(row)
    return false unless row

    if expired?(row) || !authorized?(row)
      expire(row)
      return false
    end

    row.payload['phase'] == 'queued' && !Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new.degraded?(row.tenant_id)
  end

  def dispatch
    rows = Chartwebprem::StateRecord.where(feature_id: FEATURE)
    rows.where("payload->>'phase' = 'queued' OR (payload->>'phase' = 'ready' AND payload->>'expires_at' <= ?)", Time.current.utc.iso8601)
        .select(:id, :tenant_id).find_each { |row| self.class.perform_later(row.tenant_id, row.id) }
  end

  def expired?(row)
    Time.iso8601(row.payload.fetch('expires_at')) <= Time.current
  end

  def authorized?(row)
    Account.active.exists?(id: row.tenant_id) && AccountUser.administrator.exists?(account_id: row.tenant_id, user_id: row.created_by)
  end

  def expire(row)
    row.with_lock do
      data = row.payload.except('blob', 'report').merge('phase' => 'expired')
      row.update!(payload: data, version: row.version + 1) unless row.payload['phase'] == 'expired'
    end
  end

  def complete(row, bytes)
    blob = Chartwebprem::RuntimePrimitives.encrypt_aes_gcm(SERVICE.blob_key(row.tenant_id, row.id), bytes)
    payload = row.payload.except('report').merge('phase' => 'ready', 'checksum' => Digest::SHA256.hexdigest(bytes), 'blob' => blob)
    secret = Chartwebprem::CompositionRoot.signing_secret!
    repo = Chartwebprem::Persistence::DomainRepository.new(account: Account.find(row.tenant_id), user: User.find(row.created_by),
                                                           feature: SERVICE::FEATURE_ID, signing_secret: secret)
    repo.update_state(tenant_id: row.tenant_id, feature_id: SERVICE::FEATURE_ID, id: row.id, expected_version: row.version, payload: payload)
  end
end
