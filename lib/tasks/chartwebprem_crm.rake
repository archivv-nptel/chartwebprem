namespace :chartwebprem do
  desc 'Serve the authenticated v1 CRM context RPC over mutual TLS'
  task crm: :environment do
    require 'grpc'
    Chartwebprem::CompositionRoot.signing_secret!
    certs = { private_key: File.binread(ENV.fetch('CHARTWEBPREM_CRM_KEY')),
              cert_chain: File.binread(ENV.fetch('CHARTWEBPREM_CRM_CERT')) }
    credentials = GRPC::Core::ServerCredentials.new(File.binread(ENV.fetch('CHARTWEBPREM_CRM_CA')), [certs], true)
    server = GRPC::RpcServer.new(pool_size: ActiveRecord::Base.connection_pool.size, max_waiting_requests: 16,
                                 server_args: { 'grpc.max_receive_message_length' => 512, 'grpc.max_connection_age_ms' => 300_000 })
    server.add_http2_port(ENV.fetch('CHARTWEBPREM_CRM_BIND', '127.0.0.1:50565'), credentials)
    server.handle(Chartwebprem::CrmCheck.new)
    server.run_till_terminated_or_interrupted(%w[INT TERM])
  end
end
