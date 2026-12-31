%w[pdf-export r01-deterministic-pdf-branded-report-export].each do |slug|
  scope "#{slug}/exports" do
    get '/', to: 'pdf_export#index', as: nil
    post '/', to: 'pdf_export#create', as: nil
    get ':id/download', to: 'pdf_export#download', as: nil
  end
end
