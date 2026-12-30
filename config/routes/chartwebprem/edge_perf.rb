%w[edge-perf edge-caching-streaming-latency-optimization].each do |slug|
  scope "#{slug}/benchmarks" do
    get '/', to: 'edge_perf#index', as: nil
    post '/', to: 'edge_perf#create', as: nil
    get 'stream', to: 'edge_perf#stream', as: nil
    get ':id', to: 'edge_perf#show', as: nil
  end
end
