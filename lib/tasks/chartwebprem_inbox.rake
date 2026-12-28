namespace :chartwebprem do
  desc 'Serve the authenticated v1 bidirectional inbox RPC over mutual TLS'
  task inbox: :environment do
    require 'grpc'
    Chartwebprem::CompositionRoot.signing_secret!
    certs = { private_key: File.binread(ENV.fetch('CHARTWEBPREM_INBOX_KEY')),
              cert_chain: File.binread(ENV.fetch('CHARTWEBPREM_INBOX_CERT')) }
    credentials = GRPC::Core::ServerCredentials.new(File.binread(ENV.fetch('CHARTWEBPREM_INBOX_CA')), [certs], true)
    server = GRPC::RpcServer.new(pool_size: ActiveRecord::Base.connection_pool.size, max_waiting_requests: 16,
                                 server_args: { 'grpc.max_receive_message_length' => 262_160, 'grpc.max_connection_age_ms' => 300_000 })
    server.add_http2_port(ENV.fetch('CHARTWEBPREM_INBOX_BIND', '127.0.0.1:50561'), credentials)
    server.handle(Chartwebprem::InboxStream.new)
    server.run_till_terminated_or_interrupted(%w[INT TERM])
  end
end
