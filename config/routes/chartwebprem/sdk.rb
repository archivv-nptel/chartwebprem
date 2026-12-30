%w[sdk-grants frozen-v1-0-openapi-grpc-typed-client-sdks].each do |slug|
  scope "#{slug}/grants", controller: :sdk_grants do
    get '/', action: :index, as: nil
    post '/', action: :create, as: nil
    get 'stream', action: :stream, as: nil
    post ':id/rotate', action: :rotate, as: nil
    get ':id', action: :show, as: nil
    patch ':id', action: :update, as: nil
    delete ':id', action: :destroy, as: nil
  end
end

scope 'sdk/v1', controller: :sdk_access do
  post 'verify', action: :invoke, defaults: { operation: 'inspect_grant' }, as: nil
  get 'openapi.json', action: :contract, as: nil
  %w[list_campaigns list_conversations change_status inspect_grant].each do |operation|
    post operation, action: :invoke, defaults: { operation: operation }, as: nil
  end
end
