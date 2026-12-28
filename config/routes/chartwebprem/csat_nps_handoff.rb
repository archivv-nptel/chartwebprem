%w[csat-nps csat-nps-handoff-to-r22-surveys].each do |slug|
  scope "#{slug}/invitations", controller: :csat_nps_handoff do
    get 'stream', action: :stream, as: nil
    get 'conversations/:display', action: :show, as: nil
    post ':id/response', action: :receive, as: nil
    post ':id/retry', action: :retry_delivery, as: nil
  end
end
