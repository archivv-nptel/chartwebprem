# frozen_string_literal: true

channels = %w[webhook mailbox]
%w[email-edge r25-branded-email-edge-inbound-reply-pipe].each do |slug|
  scope "#{slug}/deliveries", controller: :email_edge do
    get '/', action: :index, as: nil
    post '/', action: :create, as: nil
    get 'stream', action: :stream, as: nil
    get ':id', action: :show, as: nil
    patch ':id', action: :update, as: nil
  end

  channels.each do |channel|
    post "#{slug}/replies/#{channel}", to: 'email_replies#create', defaults: { channel: channel }, as: nil
  end
end
