%w[crdt-collab r11-crdt-multiplayer-co-editing-presence].each do |slug|
  scope "#{slug}/drafts/:display_id" do
    post 'session', to: 'crdt_collab#create', as: nil
    put 'checkpoint', to: 'crdt_collab#update', as: nil
  end
end
