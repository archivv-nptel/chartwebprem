class Chartwebprem::WorkflowReceiver
  BRIDGE = Chartwebprem::Batch3::F13CloudeventsBridge
  TRANSPORT = Chartwebprem::ContractTransport

  def self.digest(payload)
    Digest::SHA256.hexdigest([payload.fetch('destination'), encode(payload.fetch('event'))].to_json)
  end

  def self.encode(event)
    event.sort.to_h.merge('data' => event.fetch('data').sort.to_h).to_json
  end

  def initialize
    @client = TRANSPORT.new('R03')
  end

  def destination
    Digest::SHA256.hexdigest(@client.endpoint.to_s)
  end

  def valid?(row)
    event = row.payload.fetch('event')
    event['tenantid'] == row.tenant_id.to_s && event['id'] == row.id && event['type'] == BRIDGE::EVENT_TYPE &&
      row.payload_sha256 == self.class.digest(row.payload)
  rescue KeyError, TypeError, NoMethodError
    false
  end

  def deliver(row)
    raise TRANSPORT::Rejected unless valid?(row)

    body = self.class.encode(row.payload.fetch('event'))
    digest = Digest::SHA256.hexdigest(body)
    receipt = @client.post(body, headers(row, digest), destination: row.payload.fetch('destination'))
    raise TRANSPORT::Rejected unless acknowledged?(row, digest, receipt)

    receipt.fetch('signature')
  end

  private

  def sign(value)
    secret = ENV.fetch('CHARTWEBPREM_R03_SIGNING_KEY', '')
    raise TRANSPORT::Unavailable if secret.bytesize < 32

    OpenSSL::HMAC.hexdigest('SHA256', secret, value)
  end

  def headers(row, digest)
    now = Time.current.to_i.to_s
    { 'Content-Type' => 'application/cloudevents+json', 'Idempotency-Key' => row.id, 'X-Contract-Version' => BRIDGE::CONTRACT_VERSION,
      'X-R21-Time' => now, 'X-R21-Signature' => sign("event.#{row.tenant_id}.#{row.id}.#{now}.#{digest}") }
  end

  def acknowledged?(row, digest, receipt)
    expected = { 'id' => row.id, 'tenantid' => row.tenant_id.to_s, 'sha256' => digest, 'status' => 'accepted' }
    return false unless receipt.is_a?(Hash) && receipt.except('signature') == expected && receipt['signature'].is_a?(String)

    ActiveSupport::SecurityUtils.secure_compare(sign("accepted.#{row.tenant_id}.#{row.id}.#{digest}"), receipt.fetch('signature'))
  end
end
