%w[billing-entitlements stripe-usage-metering-self-serve-billing].each do |slug|
  scope "#{slug}/billing" do
    get '/', to: 'billing_entitlements#show', as: nil
    get 'stream', to: 'billing_entitlements#stream', as: nil
    post 'portal', to: 'billing_entitlements#portal', as: nil
    post 'stripe', to: 'billing_deliveries#stripe', as: nil
    post 'telemetry', to: 'billing_deliveries#telemetry', as: nil
  end
end
