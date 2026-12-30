require 'net/http'
require 'json'

class ChartWebPremClient
  OPERATIONS = JSON.parse(File.read(File.join(__dir__, 'openapi.json'))).fetch('paths').keys.freeze

  def initialize(origin, key)
    @uri = URI.parse(origin)
    raise ArgumentError unless @uri.is_a?(URI::HTTPS) && @uri.host && @uri.path.empty?
    raise ArgumentError if @uri.userinfo || @uri.query || @uri.fragment

    @key = key
  end

  OPERATIONS.each do |path|
    define_method(path.split('/').last) do |payload|
      request = Net::HTTP::Post.new(path, 'Content-Type' => 'application/json', 'Authorization' => "Bearer #{@key}")
      request.body = JSON.generate(payload)
      response = client.request(request)
      raise IOError, "Account gateway HTTP #{response.code}" unless response.is_a?(Net::HTTPOK)

      JSON.parse(response.body, symbolize_names: true)
    end
  end

  private

  def client
    http = Net::HTTP.new(@uri.host, @uri.port, nil)
    http.use_ssl = true
    http.open_timeout = 5
    http.write_timeout = 5
    http.read_timeout = 5
    http
  end
end
