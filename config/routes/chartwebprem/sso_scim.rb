# frozen_string_literal: true

%w[sso-scim sso-saml-oidc-scim-immutable-audit-log].each do |slug|
  scope "#{slug}/bindings", controller: :sso_scim do
    get '/', action: :index, as: nil
    post '/', action: :create, as: nil
    get 'stream', action: :stream, as: nil
    get ':id', action: :show, as: nil
    patch ':id', action: :update, as: nil
    delete ':id', action: :destroy, as: nil
  end
end
