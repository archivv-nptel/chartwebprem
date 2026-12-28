%w[kb-deflection r42-knowledge-base-autonomous-deflection].each do |slug|
  scope "#{slug}/articles", controller: :kb_deflection do
    get '/', action: :index, as: nil
    post '/', action: :create, as: nil
    get 'stream', action: :stream, as: nil
    post 'ticket', action: :ticket, as: nil
    post 'deflect', action: :deflect, as: nil
    post 'preview', action: :preview, as: nil
    post ':id/delta', action: :delta, as: nil
    post ':id/compact', action: :compact, as: nil
    get ':id', action: :show, as: nil
    patch ':id', action: :update, as: nil
    delete ':id', action: :destroy, as: nil
  end
end
