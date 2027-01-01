%w[feature-flags r16-feature-flags-controlled-rollout-sdk].each do |slug|
  scope "#{slug}/rollouts" do
    get '/', to: 'feature_flags#index', as: nil
    post '/', to: 'feature_flags#create', as: nil
    get 'stream', to: 'feature_flags#stream', as: nil
    get ':id', to: 'feature_flags#show', as: nil
    post ':id/disable', to: 'feature_flags#disable', as: nil
  end
end
