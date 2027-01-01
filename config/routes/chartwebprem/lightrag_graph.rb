# frozen_string_literal: true

%w[lightrag-graph r42-lightrag-multi-hop-context-enrichment].each do |slug|
  get "#{slug}/context", to: 'lightrag_graph#index', as: nil
  post "#{slug}/context", to: 'lightrag_graph#create', as: nil
end
