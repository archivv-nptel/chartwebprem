%w[revenue-sla-engine r26-revenue-tier-renewal-aware-sla-engine].each do |slug|
  post "#{slug}/:id/snapshots", to: 'revenue_sla_engine#snapshots', constraints: { id: /[a-f0-9-]{36}/ }, as: nil
end
