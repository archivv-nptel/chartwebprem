%w[ci-quality-suite automated-contract-load-regression-ci-suite].each do |slug|
  scope "#{slug}/snapshots", controller: :ci_quality_suite do
    get '/', action: :index, as: nil
    post '/', action: :create, as: nil
    get 'stream', action: :stream, as: nil
    post 'evaluate', action: :evaluate, as: nil
    get ':id', action: :show, as: nil
    patch ':id', action: :update, as: nil
    delete ':id', action: :destroy, as: nil
  end
end
