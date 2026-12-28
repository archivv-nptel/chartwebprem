%w[rebac-isolation rebac-tenant-isolation r22-authzed-rebac-tenant-isolation].each do |slug|
  scope "#{slug}/previews", controller: :rebac_tenant_isolation do
    get '/', action: :index, as: nil
    post '/', action: :create, as: nil
    get 'stream', action: :stream, as: nil
    post 'check', action: :check, as: nil
    post 'invalidations', action: :invalidate, as: nil
    post 'replay', action: :replay, as: nil
    get ':id', action: :show, as: nil
    patch ':id', action: :update, as: nil
    delete ':id', action: :destroy, as: nil
  end
end
