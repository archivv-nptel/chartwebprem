# R38 receives only the checked model and scrubbed input, with a short-lived
# tenant capability. Retries are bound to the same provider and trace UUID.
class Chartwebprem::RoutingProvider
  class Unavailable < StandardError; end
  class Rejected < StandardError; end

  def initialize(account, trace)
    @account = account
    @trace = trace
  end

  def call(model:, text:)
    uri = endpoint
    request = Net::HTTP::Post.new(uri, 'Content-Type' => 'application/json', 'Authorization' => "Bearer #{token(model)}",
                                       'Idempotency-Key' => @trace, 'X-Contract-Version' => Chartwebprem::Batch2::F10AiRouterDlp::CONTRACT_VERSION)
    request.body = { model: model, messages: [{ role: 'user', content: text }], max_tokens: 512, stream: false }.to_json
    data = Timeout.timeout(4, Unavailable) { response_data(client(uri), request) }
    extract(data, model)
  rescue KeyError, SystemCallError, IOError, SocketError, Timeout::Error, OpenSSL::OpenSSLError, JSON::ParserError, Net::HTTPBadResponse
    raise Unavailable
  end

  def endpoint
    uri = URI.parse(ENV.fetch('CHARTWEBPREM_R38_URL', ''))
    raise Unavailable unless uri.is_a?(URI::HTTPS) && uri.host.present? && uri.userinfo.nil? && uri.query.nil? && uri.fragment.nil?

    uri
  rescue URI::InvalidURIError
    raise Unavailable
  end

  private

  def token(model)
    secret = ENV.fetch('CHARTWEBPREM_R38_SIGNING_KEY')
    raise Unavailable if secret.bytesize < 32

    now = Time.current.to_i
    JWT.encode({ iss: 'R21', aud: 'R38', sub: @account.to_s, model: model, iat: now, exp: now + 30, jti: @trace }, secret, 'HS256')
  end

  def extract(data, model)
    raise Rejected unless data.is_a?(Hash) && data['model'] == model && data['choices'].is_a?(Array) && data['choices'].one?

    content(data.dig('choices', 0, 'message'))
  rescue TypeError
    raise Rejected
  end

  def content(message)
    raise Rejected unless message.is_a?(Hash) && message['role'] == 'assistant' && message['content'].is_a?(String)
    raise Rejected unless message['content'].present? && message['content'].bytesize <= 16_384 && message['tool_calls'].nil?

    message['content']
  end

  def client(uri)
    http = Net::HTTP.new(uri.host, uri.port, nil)
    http.use_ssl = true
    http.verify_mode = OpenSSL::SSL::VERIFY_PEER
    http.cert = OpenSSL::X509::Certificate.new(File.binread(ENV.fetch('CHARTWEBPREM_R38_CERT')))
    http.key = OpenSSL::PKey.read(File.binread(ENV.fetch('CHARTWEBPREM_R38_KEY')))
    http.ca_file = ENV.fetch('CHARTWEBPREM_R38_CA')
    http.open_timeout = 0.5
    http.read_timeout = 3
    http.write_timeout = 0.5
    http
  end

  def response_data(http, request)
    body = +''
    http.request(request) do |response|
      raise Unavailable if response.code.to_i == 429 || response.is_a?(Net::HTTPServerError)
      raise Rejected unless response.is_a?(Net::HTTPSuccess) && response.content_type == 'application/json'

      response.read_body do |chunk|
        raise Rejected if body.bytesize + chunk.bytesize > 65_536

        body << chunk
      end
    end
    JSON.parse(body)
  end
end
