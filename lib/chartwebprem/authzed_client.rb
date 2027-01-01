class Chartwebprem::AuthzedClient
  class Unavailable < StandardError; end

  PROTOCOL = Chartwebprem::AuthzedProtocol
  TOKEN = /\A[!-~]{1,1024}\z/

  def check(request)
    response = stub.request_response(PROTOCOL::RPC, request, ->(value) { value.to_proto }, ->(bytes) { PROTOCOL::RESPONSE.decode(bytes) },
                                     metadata: metadata, deadline: Time.current.utc + 0.35)
    token = response.checked_at&.token.to_s
    raise Unavailable unless token.match?(TOKEN) && [1, 2, 3].include?(response.permissionship)

    { allowed: response.permissionship == 2, token: token }
  rescue GRPC::BadStatus, GRPC::Core::CallError, Google::Protobuf::ParseError, IOError, SystemCallError, KeyError, ArgumentError
    raise Unavailable
  end

  private

  def metadata
    credential = File.binread(ENV.fetch('CHARTWEBPREM_AUTHZED_TOKEN_FILE'), 1025).strip
    raise Unavailable unless credential.match?(TOKEN)

    { 'authorization' => "Bearer #{credential}" }
  end

  def stub
    address = ENV.fetch('CHARTWEBPREM_AUTHZED_TARGET')
    raise Unavailable unless address.match?(/\A[a-zA-Z0-9.-]+:[1-9]\d{0,4}\z/) && address.split(':').last.to_i <= 65_535

    credentials = GRPC::Core::ChannelCredentials.new(read('CA'), read('KEY'), read('CERT'))
    GRPC::ClientStub.new(address, credentials, timeout: 0.35, channel_args: { 'grpc.enable_retries' => 0 })
  end

  def read(suffix)
    File.binread(ENV.fetch("CHARTWEBPREM_AUTHZED_#{suffix}"))
  end
end
