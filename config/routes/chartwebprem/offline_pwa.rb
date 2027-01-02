# frozen_string_literal: true

%w[offline-pwa offline-first-responsive-pwa-push-alerts].each do |slug|
  scope "#{slug}/devices", controller: :offline_pwa do
    get '/', action: :index, as: nil
    post '/', action: :create, as: nil
    patch ':id', action: :update, as: nil
    delete ':id', action: :destroy, as: nil
    post ':id/deliver', action: :deliver, as: nil
  end
end
