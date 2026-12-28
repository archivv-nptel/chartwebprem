%w[voice-escalation r27-live-voice-screen-share-escalation].each do |slug|
  scope "#{slug}/sessions", controller: :voice_escalation do
    get '/', action: :index, as: nil
    post '/', action: :create, as: nil
    post 'roster', action: :roster, as: nil
    post 'exchange', action: :exchange, as: nil
    get 'stream', action: :stream, as: nil
    get 'page/:cursor', action: :index, as: nil
    get 'conversations/:display', action: :current, as: nil
    get ':id', action: :show, as: nil
    post ':id/callback', action: :callback, as: nil
    post ':id/join', action: :join, as: nil
    post ':id/stop', action: :stop, as: nil
  end
end
