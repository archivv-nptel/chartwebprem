%w[collision-lock multiplayer-agent-collision-lock-live-co-drafting].each do |slug|
  scope "#{slug}/conversations/:conversation_id", constraints: { conversation_id: /[1-9]\d{0,9}/ } do
    post 'lease', to: 'collision_lock#create', as: nil
    delete 'lease', to: 'collision_lock#destroy', as: nil
  end
end
