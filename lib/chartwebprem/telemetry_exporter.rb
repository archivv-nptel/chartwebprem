# OTLP/HTTP JSON. Every span has a stable ID so a partial failure or a lost
# acknowledgement can be retried without creating a second metering event.
class Chartwebprem::TelemetryExporter
  class Unavailable < StandardError; end

  def call(tenant, rows)
    uri = endpoint
    request = Net::HTTP::Post.new(uri, 'Content-Type' => 'application/json', 'Accept' => 'application/json',
                                       'Idempotency-Key' => Digest::SHA256.hexdigest(rows.map(&:id).sort.join(',')))
    request.body = batch(tenant, rows).to_json
    Timeout.timeout(4, Unavailable) { acknowledge(client(uri), request) }
  rescue KeyError, SystemCallError, IOError, SocketError, Timeout::Error, OpenSSL::OpenSSLError, JSON::ParserError, Net::HTTPBadResponse,
         URI::InvalidURIError
    raise Unavailable
  end

  def batch(tenant, rows)
    raise ArgumentError unless rows.size.between?(1, 100) && rows.all? { |row| row.tenant_id == tenant }

    resource = { attributes: attributes('service.name' => 'chartwebprem', 'tenant.id' => tenant.to_s) }
    scope = { name: 'R21', version: '1.0.0' }
    { resourceSpans: [{ resource: resource, scopeSpans: [{ scope: scope, spans: rows.map { |row| span(row) } }] }] }
  end

  private

  def endpoint
    uri = URI.parse(ENV.fetch('CHARTWEBPREM_R07_TRACES_URL'))
    raise Unavailable unless uri.is_a?(URI::HTTPS) && uri.host.present? && uri.userinfo.nil? && uri.query.nil? && uri.fragment.nil?

    uri
  end

  def span(row)
    data = row.payload
    ending = Integer(data.fetch('at'))
    duration = (data.fetch('latency_ms', 0) * 1_000_000).round
    id = row.id.delete('-')
    canonical = data.slice('feature', 'operation', 'units', 'cost_usd', 'reason').merge('event.id' => row.id, 'event.type' => row.event_type)
    { traceId: id, spanId: Digest::SHA256.hexdigest(id)[0, 16], name: "r21.#{data.fetch('kind')}", kind: 1,
      startTimeUnixNano: (ending - duration).to_s, endTimeUnixNano: ending.to_s, attributes: attributes(canonical),
      status: { code: data['status'] == 'error' ? 2 : 1 } }
  end

  def attributes(data)
    data.map do |key, value|
      encoded = case value
                when Integer then { intValue: value.to_s }
                when Float then { doubleValue: value }
                else { stringValue: value.to_s }
                end
      { key: key, value: encoded }
    end
  end

  def client(uri)
    http = Net::HTTP.new(uri.host, uri.port, nil)
    http.use_ssl = true
    http.verify_mode = OpenSSL::SSL::VERIFY_PEER
    http.cert = OpenSSL::X509::Certificate.new(File.binread(ENV.fetch('CHARTWEBPREM_R07_CERT')))
    http.key = OpenSSL::PKey.read(File.binread(ENV.fetch('CHARTWEBPREM_R07_KEY')))
    http.ca_file = ENV.fetch('CHARTWEBPREM_R07_CA')
    http.open_timeout = 0.5
    http.read_timeout = 3
    http.write_timeout = 0.5
    http
  end

  def acknowledge(http, request)
    body = +''
    http.request(request) do |response|
      raise Unavailable unless response.code == '200' && response.content_type == 'application/json'

      response.read_body do |chunk|
        raise Unavailable if body.bytesize + chunk.bytesize > 4096

        body << chunk
      end
    end
    validate_receipt(body)
  end

  def validate_receipt(body)
    receipt = JSON.parse(body)
    raise Unavailable unless receipt.is_a?(Hash) && receipt.except('partialSuccess').empty?

    partial = receipt.fetch('partialSuccess', {})
    raise Unavailable unless partial.is_a?(Hash) && [0, '0'].include?(partial.fetch('rejectedSpans', 0))
  end
end
