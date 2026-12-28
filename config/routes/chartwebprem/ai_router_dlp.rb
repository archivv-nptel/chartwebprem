%w[ai-router ai-router-dlp r38-unified-ai-router-dlp-guardrails].each do |slug|
  scope "#{slug}/policies", controller: :ai_router_dlp do
    get '/', action: :index, as: nil
    post '/', action: :create, as: nil
    get 'stream', action: :stream, as: nil
    post ':id/completions', action: :complete, as: nil
    get ':id', action: :show, as: nil
    patch ':id', action: :update, as: nil
    delete ':id', action: :destroy, as: nil
  end
end
