# frozen_string_literal: true

require 'net/http'

class Chartwebprem::R25Relay
  include Chartwebprem::RuntimePrimitives

  class Rejected < StandardError; end

  CONTRACT = 'contracts.download.rpc.v1'
  EVENT = 'com.meridian.r21.r25_branded_email_edge_inbound_reply_pipe.v1'
  ID = /\A[a-zA-Z0-9._@+-]{1,180}\z/
  DOMAIN = /\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+\z/
  attr_reader :domain

  def initialize(tenant)
    @tenant = tenant
    @bucket = "r25:#{tenant}"
    @breaker = TenantCircuitBreaker.new
    @secret = ENV["CHARTWEBPREM_R25_SECRET_#{tenant}"].to_s
    @domain = ENV["CHARTWEBPREM_R25_DOMAIN_#{tenant}"].to_s
    raise CircuitOpenError unless ENV['CHARTWEBPREM_R25_ENABLED'] == 'true' && @secret.strip.bytesize >= 32
    raise CircuitOpenError unless domain.bytesize <= 253 && domain.match?(DOMAIN)
  end

  def token(id)
    mac(['reply', @tenant, id])
  end

  def authenticate!(channel, stamp, signature, body)
    raise NotFoundError unless stamp.to_s.match?(/\A\d{10}\z/) && (Time.current.to_i - stamp.to_i).abs <= 300
    raise NotFoundError unless Chartwebprem::AuthGuard.secure_compare(mac([channel, stamp, body]), signature.to_s)
  end

  def deliver(id, address, text)
    check_health! if @breaker.open?(@bucket)
    send_delivery(id, address, text)
  rescue Redis::BaseError, RedisClient::Error, ConnectionPool::TimeoutError
    raise CircuitOpenError
  end

  private

  def send_delivery(id, address, text)
    body = JSON.generate(contract: CONTRACT, type: EVENT, tenant_id: @tenant, delivery_id: id, sender_domain: domain,
                         recipient_email: address, message_text: text, dkim: true, mta_sts: 'enforce', reply_token: token(id))
    response = send_request(id, body)
    raise Rejected if response.is_a?(Net::HTTPClientError) && response.code != '429'

    receipt = validate_receipt(id, response)
    @breaker.record_success(@bucket)
    receipt
  rescue NotFoundError, CircuitOpenError, JSON::ParserError
    @breaker.record_failure(@bucket)
    raise CircuitOpenError
  end

  def mac(data)
    Chartwebprem::RuntimePrimitives.hmac_sha256(@secret, data)
  end

  def send_request(id, body)
    stamp = Time.current.to_i.to_s
    headers = { 'Content-Type' => 'application/json', 'Idempotency-Key' => id, 'X-R25-Timestamp' => stamp,
                'X-R25-Signature' => mac(['dispatch', stamp, body]) }
    connect { |http, uri| http.post(uri.request_uri, body, headers) }
  end

  def check_health!
    probe = Redis::Alfred.with { |client| client.set("chartwebprem:probe:#{@bucket}", '1', nx: true, ex: 15) }
    raise CircuitOpenError unless probe && connect { |http, _uri| http.get('/healthz') }.is_a?(Net::HTTPSuccess)

    @breaker.record_success(@bucket)
  end

  def connect
    uri = URI.parse(ENV['CHARTWEBPREM_R25_URL'].to_s)
    raise CircuitOpenError unless uri.is_a?(URI::HTTPS) && uri.host.present? && !uri.userinfo && !uri.fragment && !uri.query

    Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 1.5, read_timeout: 5, write_timeout: 5) do |http|
      yield http, uri
    end
  rescue IOError, SocketError, SystemCallError, Timeout::Error, URI::InvalidURIError, Net::ProtocolError, OpenSSL::SSL::SSLError
    raise CircuitOpenError
  end

  def validate_receipt(id, response)
    raise CircuitOpenError unless response.is_a?(Net::HTTPSuccess) && response.body.to_s.bytesize.between?(1, 4096)

    authenticate!('receipt', response['X-R25-Timestamp'], response['X-R25-Signature'], response.body)
    data = JSON.parse(response.body)
    expected = { 'contract' => CONTRACT, 'tenant_id' => @tenant, 'delivery_id' => id, 'dkim' => 'signed',
                 'mta_sts' => 'enforce', 'status' => 'delivered' }
    raise CircuitOpenError unless data.is_a?(Hash) && data.except('receipt_id') == expected
    raise CircuitOpenError unless data['receipt_id'].is_a?(String) && data['receipt_id'].match?(ID)

    data['receipt_id']
  end
end
