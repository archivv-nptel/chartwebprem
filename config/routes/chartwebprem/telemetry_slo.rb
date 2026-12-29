%w[telemetry-slo r07-telemetry-error-usage-metering-hook].each do |slug|
  scope "#{slug}/windows", controller: :telemetry_slo do
    get '/', action: :index, as: nil
    post '/', action: :create, as: nil
    get 'stream', action: :stream, as: nil
    post 'retry', action: :retry_failed, as: nil
    get ':id', action: :show, as: nil
    patch ':id', action: :update, as: nil
    delete ':id', action: :destroy, as: nil
  end
end
