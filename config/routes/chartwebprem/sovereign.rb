# frozen_string_literal: true

%w[sovereign-bundle air-gapped-sovereign-docker-helm-bundle].each do |slug|
  scope "#{slug}/releases", controller: :sovereign_bundle do
    get '/', action: :index, as: nil
    post '/', action: :create, as: nil
    patch ':id', action: :update, as: nil
    delete ':id', action: :destroy, as: nil
  end
end
