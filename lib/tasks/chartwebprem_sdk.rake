namespace :chartwebprem do
  desc 'Run the frozen account gateway over mutual TLS'
  task sdk: :environment do
    require 'grpc'
    root = File.binread(ENV.fetch('CWP_SDK_CLIENT_CA'))
    server_key = File.binread(ENV.fetch('CWP_SDK_SERVER_KEY'))
    certificate = File.binread(ENV.fetch('CWP_SDK_SERVER_CERT'))
    identity = { private_key: server_key, cert_chain: certificate }
    credentials = GRPC::Core::ServerCredentials.new(root, [identity], true)
    options = { 'grpc.max_receive_message_length' => 4096 }
    server = GRPC::RpcServer.new(pool_size: Integer(ENV.fetch('CWP_SDK_THREADS', '3')), server_args: options)
    server.add_http2_port(ENV.fetch('CWP_SDK_BIND', '127.0.0.1:50051'), credentials)
    server.handle(Chartwebprem::SdkRpc.new)
    server.run_till_terminated_or_interrupted(%w[INT TERM])
  end
end
