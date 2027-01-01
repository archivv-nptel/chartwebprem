%w[e2ee-vault r08-zero-knowledge-e2ee-sensitive-vault-mode].each do |slug|
  scope "#{slug}/secrets", controller: :e2ee_vault do
    get '/', action: :index, as: nil
    post '/', action: :create, as: nil
    get 'stream', action: :stream, as: nil
    get ':id', action: :show, as: nil
    patch ':id', action: :update, as: nil
    delete ':id', action: :destroy, as: nil
  end
end
