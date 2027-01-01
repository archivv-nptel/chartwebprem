%w[embedded-analytics r37-embedded-analytics-executive-dashboards].each do |slug|
  scope "#{slug}/reports" do
    get '/', to: 'embedded_analytics#index', as: nil
    post '/', to: 'embedded_analytics#create', as: nil
    post 'embed', to: 'embedded_analytics#embed', as: nil
    delete ':id', to: 'embedded_analytics#destroy', as: nil
  end
end
