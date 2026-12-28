class Chartwebprem::SlaCallbackJob < ApplicationJob
  queue_as :medium
  CALLBACK = Chartwebprem::SlaCallback

  def perform
    pending.order(:updated_at).limit(50).pluck(:id).each do |id|
      event = pending.find_by(id: id)
      next unless event && claim(event)

      deliver(event)
    end
  end

  private

  def pending
    scope = Chartwebprem::OutboxEvent.where(feature_id: CALLBACK::FEATURE, event_type: CALLBACK::EVENT)
    scope.where(status: 'pending').or(scope.where(status: 'sending', updated_at: ...2.minutes.ago))
  end

  def claim(event)
    event.with_lock do
      next false unless pending.exists?(id: event.id)

      event.update!(status: 'sending', attempts: event.attempts + 1)
    end
  end

  def deliver(event)
    hook = CALLBACK.subscriptions(event.tenant_id).find_by(id: event.payload['hook'])
    return event.update!(status: 'cancelled') unless deliverable?(event, hook)

    body = event.payload.fetch('data').to_json
    SafeFetch.fetch(hook.url, method: :post, body: body, headers: headers(hook, event, body),
                              open_timeout: 2, read_timeout: 5, validate_content_type: false, max_bytes: 16_384) { |_result| nil }
    event.update!(status: 'delivered')
  rescue SafeFetch::Error, SocketError, Timeout::Error
    event.update!(status: event.attempts < 5 ? 'pending' : 'failed')
  end

  def deliverable?(event, hook)
    hook&.account&.active? && hook.secret.present? && hook.url.start_with?('https://') &&
      Digest::SHA256.hexdigest(hook.url) == event.payload['url_hash'] && CALLBACK.digest(event.payload) == event.payload_sha256
  end

  def headers(hook, event, body)
    time = Time.current.to_i.to_s
    signature = OpenSSL::HMAC.hexdigest('SHA256', hook.secret, "#{time}.#{body}")
    { 'Content-Type' => 'application/json', 'X-Chatwoot-Delivery' => event.id,
      'X-Chatwoot-Timestamp' => time, 'X-Chatwoot-Signature' => "sha256=#{signature}" }
  end
end
