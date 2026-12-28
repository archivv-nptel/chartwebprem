# A deployment-owned mTLS endpoint. No customer text or contact identifiers leave Rails.
class Chartwebprem::SlaEvaluator
  class Unavailable < StandardError; end

  def initialize(account)
    @account = account
  end

  def call(input:, timers:, source_spans:)
    body = { version: 1, tenant: @account.id, priority: input.fetch(:policy).fetch('priority'),
             breach: timers.fetch('breach_state'), signals: source_spans.filter_map { |span| span['matched_keyword'] }.uniq }
    uri = URI.parse(ENV.fetch('CHARTWEBPREM_R38_SLA_URL'))
    raise Unavailable unless uri.is_a?(URI::HTTPS) && uri.userinfo.nil? && uri.query.nil? && uri.fragment.nil?

    request = Net::HTTP::Post.new(uri, 'Content-Type' => 'application/json', 'Accept' => 'application/json')
    request.body = body.to_json
    Timeout.timeout(0.85, Unavailable) { response_data(client(uri), request) }
  end

  private

  def client(uri)
    http = Net::HTTP.new(uri.host, uri.port, nil)
    http.use_ssl = true
    http.verify_mode = OpenSSL::SSL::VERIFY_PEER
    http.cert = OpenSSL::X509::Certificate.new(File.binread(ENV.fetch('CHARTWEBPREM_R38_CERT')))
    http.key = OpenSSL::PKey.read(File.binread(ENV.fetch('CHARTWEBPREM_R38_KEY')))
    http.ca_file = ENV.fetch('CHARTWEBPREM_R38_CA')
    http.open_timeout = 0.25
    http.read_timeout = 0.5
    http.write_timeout = 0.1
    http
  end

  def response_data(client, request)
    body = +''
    client.request(request) do |response|
      raise Unavailable unless response.is_a?(Net::HTTPSuccess) && response.content_type == 'application/json'

      response.read_body do |chunk|
        raise Unavailable if body.bytesize + chunk.bytesize > 4096

        body << chunk
      end
    end
    JSON.parse(body)
  end
end
