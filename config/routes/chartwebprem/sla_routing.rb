%w[sla-routing sla-timers-escalation-routing].each do |slug|
  scope "#{slug}/policies", controller: :sla_routing do
    get '/', action: :index, as: nil
    post '/', action: :create, as: nil
    get 'stream', action: :stream, as: nil
    post 'evaluate', action: :evaluate, as: nil
    post ':id/watch', action: :watch, as: nil
    get ':id', action: :show, as: nil
    patch ':id', action: :update, as: nil
    delete ':id', action: :destroy, as: nil
  end
end
