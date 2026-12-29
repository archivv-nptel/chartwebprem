# Only deployment configuration selects the destination and trust roots.
# Never follow redirects or use a host proxy for capability-bearing traffic.
class Chartwebprem::ContractTransport
  class Unavailable < StandardError; end
  class Rejected < StandardError; end

  def initialize(provider, timeout: 4)
    @prefix = "CHARTWEBPREM_#{provider}_"
    @timeout = timeout
  end

  def endpoint
    uri = URI.parse(ENV.fetch("#{@prefix}URL", ''))
    raise Unavailable unless uri.is_a?(URI::HTTPS) && uri.host.present? && uri.userinfo.nil? && uri.query.nil? && uri.fragment.nil?

    uri
  rescue URI::InvalidURIError
    raise Unavailable
  end

  def post(body, headers, destination: nil)
    uri = endpoint
    raise Unavailable if destination && destination != Digest::SHA256.hexdigest(uri.to_s)

    request = Net::HTTP::Post.new(uri, { 'Content-Type' => 'application/json', 'Accept' => 'application/json' }.merge(headers))
    request.body = body
    Timeout.timeout(@timeout, Unavailable) { exchange(client(uri), request) }
  rescue KeyError, SystemCallError, IOError, SocketError, Timeout::Error, OpenSSL::OpenSSLError, Net::HTTPBadResponse
    raise Unavailable
  end

  private

  def client(uri)
    http = Net::HTTP.new(uri.host, uri.port, nil)
    http.use_ssl = true
    http.verify_mode = OpenSSL::SSL::VERIFY_PEER
    http.cert = OpenSSL::X509::Certificate.new(File.binread(ENV.fetch("#{@prefix}CERT")))
    http.key = OpenSSL::PKey.read(File.binread(ENV.fetch("#{@prefix}KEY")))
    http.ca_file = ENV.fetch("#{@prefix}CA")
    http.max_retries = 0
    http.open_timeout = [0.5, @timeout].min
    http.read_timeout = @timeout
    http.write_timeout = [0.5, @timeout].min
    http
  end

  def exchange(http, request)
    body = +''.b
    http.request(request) do |response|
      raise Unavailable if response.code.to_i == 429 || response.is_a?(Net::HTTPServerError)
      raise Rejected unless response.is_a?(Net::HTTPSuccess) && response.content_type == 'application/json'

      response.read_body do |chunk|
        raise Rejected if body.bytesize + chunk.bytesize > 65_536

        body << chunk
      end
    end
    JSON.parse(body)
  rescue JSON::ParserError
    raise Rejected
  end
end
