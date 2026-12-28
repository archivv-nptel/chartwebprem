class Chartwebprem::SurveyPublisher
  class Unavailable < StandardError; end

  def self.endpoint
    url = URI.parse(ENV.fetch('CHARTWEBPREM_R22_SURVEY_URL', ''))
    raise Unavailable unless url.is_a?(URI::HTTPS) && url.userinfo.nil? && url.query.nil? && url.fragment.nil?

    url
  rescue URI::InvalidURIError
    raise Unavailable
  end

  def self.destination
    Digest::SHA256.hexdigest(endpoint.to_s)
  end

  def call(row)
    uri = self.class.endpoint
    request = Net::HTTP::Post.new(uri, 'Content-Type' => 'application/cloudevents+json', 'Idempotency-Key' => row.id)
    request.body = envelope(row).to_json
    receipt = Timeout.timeout(4, Unavailable) { deliver(client(uri), request) }
    raise Unavailable unless receipt.is_a?(Hash) && receipt['invitation_id'] == row.id && receipt['accepted'] == true
  rescue KeyError, SystemCallError, IOError, SocketError, Timeout::Error, OpenSSL::OpenSSLError, JSON::ParserError, Net::HTTPBadResponse
    raise Unavailable
  end

  private

  def envelope(row)
    data = { invitation_id: row.id, conversation_id: row.payload.fetch('ticket'), survey_type: row.payload.fetch('survey_type') }
    Chartwebprem::RuntimePrimitives.cloud_event(type: row.event_type, source: '/api/v2/chartwebprem/csat-nps', subject: row.id,
                                                tenant_id: row.tenant_id.to_s, data: data).merge('id' => row.id, 'time' => row.created_at.utc.iso8601)
  end

  def client(uri)
    http = Net::HTTP.new(uri.host, uri.port, nil)
    http.use_ssl = true
    http.verify_mode = OpenSSL::SSL::VERIFY_PEER
    http.cert = OpenSSL::X509::Certificate.new(File.binread(ENV.fetch('CHARTWEBPREM_R22_CERT')))
    http.key = OpenSSL::PKey.read(File.binread(ENV.fetch('CHARTWEBPREM_R22_KEY')))
    http.ca_file = ENV.fetch('CHARTWEBPREM_R22_CA')
    http.open_timeout = 1
    http.read_timeout = 2
    http.write_timeout = 1
    http
  end

  def deliver(http, request)
    body = +''
    http.request(request) do |response|
      raise Unavailable unless response.is_a?(Net::HTTPSuccess) && response.content_type == 'application/json'

      response.read_body do |chunk|
        raise Unavailable if body.bytesize + chunk.bytesize > 4096

        body << chunk
      end
    end
    JSON.parse(body)
  end
end
