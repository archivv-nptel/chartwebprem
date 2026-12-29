%w[hybrid-search r24-hybrid-lexical-vector-search-adapter].each do |slug|
  scope "#{slug}/checkpoints", controller: :hybrid_search do
    get '/', action: :index, as: nil
    post '/', action: :create, as: nil
    get 'stream', action: :stream, as: nil
    get ':id', action: :show, as: nil
    patch ':id', action: :update, as: nil
    delete ':id', action: :destroy, as: nil
    post ':id/search', action: :search, as: nil
  end
end
