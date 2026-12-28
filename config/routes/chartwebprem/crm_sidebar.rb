%w[crm-sidebar r26-crm-account-context-sidebar].each do |slug|
  scope "#{slug}/profiles", controller: :crm_sidebar do
    get '/', action: :index, as: nil
    post '/', action: :create, as: nil
    get 'stream', action: :stream, as: nil
    post 'ticket', action: :ticket, as: nil
    get 'audit', action: :audit, as: nil
    post 'publish', action: :publish, as: nil
    get 'conversations/:display', action: :context, as: nil
    post ':id/check', action: :check, as: nil
    get ':id', action: :show, as: nil
    patch ':id', action: :update, as: nil
    delete ':id', action: :destroy, as: nil
  end
end
