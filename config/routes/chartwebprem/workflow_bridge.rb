%w[cloudevents-bridge r03-cloudevents-durable-workflow-bridge].each do |slug|
  scope "#{slug}/events", controller: :cloudevents_bridge do
    get '/', action: :index, as: nil
    post '/', action: :create, as: nil
    get 'stream', action: :stream, as: nil
    get ':id', action: :show, as: nil
    post ':id/redrive', action: :redrive, as: nil
  end
end
