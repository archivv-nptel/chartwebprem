%w[omnichannel omnichannel-unified-inbox-web-wa-email].each do |slug|
  scope "#{slug}/messages", controller: :omnichannel_inbox do
    get '/', action: :index, as: nil
    post '/', action: :create, as: nil
    get 'stream', action: :stream, as: nil
    post 'handoff', action: :handoff, as: nil
    post 'ticket', action: :ticket, as: nil
    get ':id', action: :show, as: nil
    patch ':id', action: :update, as: nil
    delete ':id', action: :destroy, as: nil
  end
end
