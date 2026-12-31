class Chartwebprem::Batch5::F24PdfExport
  include Chartwebprem::RuntimePrimitives
  FEATURE_ID = 'R21-F24'.freeze
  ENTITY_KEY = 'chartwebprem_document_export_jobs_f24'.freeze
  EVENT_TYPE = 'com.meridian.r21.r01_deterministic_pdf_branded_report_export.v1'.freeze
  CONTRACT = Chartwebprem::PdfRenderer::CONTRACT

  def initialize(account:, user:, repo:)
    @account = account
    @actor = user.id
    @repo = repo
    @scope = { tenant_id: account.id, feature_id: FEATURE_ID }
    @snapshot = Chartwebprem::ReportSnapshot.new(account: account, user: user)
  end

  def index
    @repo.check_actor!(@account.id, @actor)
    rows = Chartwebprem::StateRecord.where(tenant_id: @account.id, feature_id: "operations.#{FEATURE_ID}", created_by: @actor.to_s)
    items = rows.order(created_at: :desc).limit(20).select("id, version, status, created_at, payload - 'blob' AS payload")
    { items: items.map { |row| present(row.attributes.symbolize_keys) }, snapshot: @snapshot.capture(7), contract: CONTRACT }
  end

  def submit(proof, brand, key)
    raise ValidationError unless brand.is_a?(String) && brand.match?(Chartwebprem::PdfRenderer::BRAND)

    snapshot = @snapshot.verify(proof)
    fingerprint = Digest::SHA256.hexdigest([snapshot[:digest], brand.downcase].to_json)
    result = @account.with_lock { register(snapshot, brand, key, fingerprint) }
    enqueue(result[:id]) if result.dig(:payload, 'phase') == 'queued'
    present(result)
  end

  def download(id)
    row = @repo.find_state(**@scope, id: id)
    payload = row[:payload]
    raise NotFoundError unless row[:created_by] == @actor.to_s && payload['phase'] == 'ready' && Time.iso8601(payload['expires_at']) > Time.current

    data = Chartwebprem::RuntimePrimitives.decrypt_aes_gcm(self.class.blob_key(@account.id, id), payload.fetch('blob'))
    raise ConflictError unless Digest::SHA256.hexdigest(data) == payload['checksum']

    data
  rescue ArgumentError, OpenSSL::Cipher::CipherError, KeyError
    raise ConflictError
  end

  def self.blob_key(tenant, id)
    Chartwebprem::RuntimePrimitives.hmac_sha256(Chartwebprem::CompositionRoot.signing_secret!, [FEATURE_ID, tenant, id])
  end

  private

  def enqueue(id)
    Chartwebprem::RenderReportJob.perform_later(@account.id, id)
  rescue Redis::BaseError, RedisClient::Error, ConnectionPool::TimeoutError
    Rails.logger.warn('Report retained for the recovery sweep')
  end

  def register(snapshot, brand, key, fingerprint)
    prior = @repo.replay_for(key, fingerprint)
    return prior if prior

    payload = { 'brand' => brand.downcase, 'request_digest' => fingerprint, 'report' => snapshot[:report], 'digest' => snapshot[:digest],
                'phase' => 'queued', 'expires_at' => 1.hour.from_now.utc.iso8601 }
    @repo.create_state(**@scope, actor_id: @actor, entity_key: ENTITY_KEY, payload: payload, idempotency_key: key)
  end

  def present(row)
    data = row.fetch(:payload).slice('phase', 'brand', 'digest', 'expires_at', 'checksum')
    data['phase'] = 'expired' if Time.iso8601(data.fetch('expires_at')) <= Time.current
    row.slice(:id, :version, :created_at, :replayed).merge(payload: data)
  end
end
