%w[mcp-gateway typed-mcp-server-tool-schema-contract].each do |slug|
  scope "#{slug}/invocations", controller: :mcp_gateway do
    get '/', action: :index, as: nil
    post '/', action: :rpc, as: nil
    get 'stream', action: :stream, as: nil
    get ':id', action: :show, as: nil
    post ':id/decision', action: :decide, as: nil
  end
end
