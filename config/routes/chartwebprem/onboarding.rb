%w[onboarding-importer zero-friction-importer-interactive-templates].each do |slug|
  scope "#{slug}/imports", controller: :onboarding_importer do
    get '/', action: :index, as: nil
    post '/', action: :create, as: nil
    post 'dry_run', action: :dry_run, as: nil
    get 'stream', action: :stream, as: nil
    get ':id', action: :show, as: nil
    patch ':id', action: :update, as: nil
    delete ':id', action: :destroy, as: nil
  end
end
