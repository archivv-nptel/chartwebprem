require 'stringio'
require 'active_storage/service/s3_service'

# Resolve the configured Active Storage service only. The browser never supplies
# a bucket, endpoint, local path, encryption key or checksum.
class Chartwebprem::BackupObject
  include Chartwebprem::RuntimePrimitives
  MAX_BYTES = 16.megabytes

  def initialize(account_id)
    @tenant = account_id
    @bucket = "archive:#{account_id}"
    @breaker = TenantCircuitBreaker.new
    @storage = configured_service
  end

  def upload(snapshot, rows)
    raw = { 'snapshot' => snapshot, 'rows' => rows }.to_json
    raise ValidationError if raw.bytesize > MAX_BYTES

    bytes = Chartwebprem::RuntimePrimitives.encrypt_aes_gcm(secret(snapshot), raw).to_json
    transfer { @storage.upload(path(snapshot), StringIO.new(bytes)) }
    digest = Digest::SHA256.hexdigest(bytes)
    raise ConflictError unless download(snapshot, digest) == rows

    digest
  end

  def download(snapshot, digest)
    bytes = fetch(snapshot)
    raise ConflictError unless ActiveSupport::SecurityUtils.secure_compare(Digest::SHA256.hexdigest(bytes), digest)

    payload = JSON.parse(Chartwebprem::RuntimePrimitives.decrypt_aes_gcm(secret(snapshot), JSON.parse(bytes)))
    raise ConflictError unless payload.fetch('snapshot') == snapshot

    payload.fetch('rows')
  rescue JSON::ParserError, KeyError, ArgumentError, OpenSSL::Cipher::CipherError
    raise ConflictError
  end

  def delete(snapshot)
    transfer { @storage.delete(path(snapshot)) }
  end

  private

  def configured_service
    service = ActiveStorage::Blob.service
    return service unless service.is_a?(ActiveStorage::Service::S3Service)

    config = Rails.application.config.active_storage.service_configurations.with_indifferent_access.fetch(service.name).deep_symbolize_keys
    options = config.except(:service).merge(http_open_timeout: 1.5, http_read_timeout: 5, retry_mode: 'standard', max_attempts: 4)
    ActiveStorage::Service::S3Service.new(**options)
  end

  def transfer
    raise CircuitOpenError if @breaker.open?(@bucket)

    result = yield
    @breaker.record_success(@bucket)
    result
  rescue ActiveStorage::Error, IOError, SystemCallError, Aws::S3::Errors::ServiceError, Seahorse::Client::NetworkingError
    @breaker.record_failure(@bucket)
    raise CircuitOpenError
  end

  def path(snapshot)
    uuid = snapshot.fetch('snapshot_id')
    raise ConflictError unless snapshot.fetch('tenant_id') == @tenant && uuid.match?(/\A[0-9a-f-]{36}\z/)

    "chartwebprem/archive/v1/#{@tenant}/#{uuid}.json.enc"
  end

  def fetch(snapshot)
    result = +''.b
    transfer do
      @storage.download(path(snapshot)) do |chunk|
        raise ConflictError if result.bytesize + chunk.bytesize > MAX_BYTES * 2

        result << chunk
      end
    end
    result
  end

  def secret(snapshot)
    key = ENV.fetch('CHARTWEBPREM_ARCHIVE_KEY', '')
    raise CircuitOpenError if key.strip.bytesize < 32

    Chartwebprem::RuntimePrimitives.hmac_sha256(key, ['archive-v1', @tenant, snapshot.fetch('snapshot_id')])
  end
end
