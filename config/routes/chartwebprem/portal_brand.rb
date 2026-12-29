%w[multi-brand multi-brand-help-center-portal].each do |slug|
  scope "#{slug}/brands", controller: :multi_brand_portal do
    get '/', action: :index, as: nil
    post '/', action: :create, as: nil
    get 'stream', action: :stream, as: nil
    post ':id/hooks', action: :execute_hook, as: nil
    get ':id/lens/:abi_version', action: :show, as: nil
    get ':id', action: :show, as: nil
    patch ':id', action: :update, as: nil
    delete ':id', action: :destroy, as: nil
  end
end
