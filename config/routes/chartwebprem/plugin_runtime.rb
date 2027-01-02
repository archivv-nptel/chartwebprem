# frozen_string_literal: true

%w[plugin-runtime sandboxed-plugin-marketplace-hook-runtime].each do |slug|
  scope "#{slug}/extensions", controller: :plugin_runtime do
    get '/', action: :index, as: nil
    post '/', action: :create, as: nil
    patch ':id', action: :update, as: nil
    delete ':id', action: :destroy, as: nil
    post ':id/read', action: :read, as: nil
  end
end
