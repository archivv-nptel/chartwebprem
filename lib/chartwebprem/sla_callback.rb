class Chartwebprem::SlaCallback
  EVENT = 'sla_escalation_evaluated'.freeze
  FEATURE = 'R21-F04'.freeze

  def self.subscriptions(tenant_id)
    Webhook.account_type.where(account_id: tenant_id).where('subscriptions @> ?::jsonb', [EVENT].to_json)
  end

  def self.record!(tenant_id, record)
    subscriptions(tenant_id).each do |hook|
      next unless hook.secret.present? && hook.url.start_with?('https://')

      data = record.fetch(:payload).slice('breach_state', 'timers', 'escalation_tier', 'routing_target', 'policy_id', 'conversation_id',
                                          'policy_revision')
      data.merge!('event' => EVENT, 'id' => record.fetch(:id), 'account_id' => tenant_id.to_s)
      payload = { 'hook' => hook.id, 'url_hash' => Digest::SHA256.hexdigest(hook.url), 'data' => data }
      Chartwebprem::OutboxEvent.create!(tenant_id: tenant_id, feature_id: FEATURE, event_type: EVENT,
                                        payload: payload, payload_sha256: digest(payload))
    end
  end

  def self.canonical(value)
    value.is_a?(Hash) ? value.sort.to_h.transform_values { |child| canonical(child) } : value
  end

  def self.digest(payload)
    Digest::SHA256.hexdigest(canonical(payload).to_json)
  end
end
