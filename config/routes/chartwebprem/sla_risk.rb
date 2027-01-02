%w[predictive-sla-swarm predictive-sla-breach-auto-swarm-escalation].each do |slug|
  get "#{slug}/:id/alerts", to: 'predictive_sla_swarm#alerts', constraints: { id: /[a-f0-9-]{36}/ }, as: nil
  post "#{slug}/:id/alerts/:receipt_id/acknowledge",
       to: 'predictive_sla_swarm#acknowledge',
       constraints: { id: /[a-f0-9-]{36}/, receipt_id: /[a-f0-9-]{36}/ }, as: nil
end
