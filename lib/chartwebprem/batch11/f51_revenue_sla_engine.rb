class Chartwebprem::Batch11::F51RevenueSlaEngine < Chartwebprem::TicketOperation
  FEATURE = 'R21-F51'.freeze

  def evaluate
    values = Chartwebprem::RevenueSnapshot.new(ticket.account_id, external_id).read!(now)
    due = ticket.created_at.utc + values.fetch('target_minutes').minutes
    values.merge('deadline' => due.iso8601(6), 'breached' => (ticket.first_reply_created_at || now) > due)
  end

  def execute!(key)
    row, status = super
    self.class.publish_deadline(row) if status == :created
    [row, status]
  end

  def self.publish_deadline(row)
    payload = row.result.slice('source_at', 'deadline').merge('conversation_id' => row.conversation_id, 'receipt_id' => row.id)
    Chartwebprem::OutboxEvent.create!(tenant_id: row.account_id, feature_id: FEATURE, payload: payload,
                                      payload_sha256: Digest::SHA256.hexdigest(payload.to_json), event_type: 'com.meridian.r21.revenue_deadline.v1')
  end

  private

  def external_id
    bindings = settings('companies')['companies']
    raise Invalid unless bindings.is_a?(Hash) && bindings.size.between?(1, 200)

    external = bindings[company_id.to_s]
    raise Invalid unless external.is_a?(String) && external.match?(/\A[a-zA-Z0-9_.-]{1,80}\z/)

    external
  end

  def company_id
    contact = ticket.account.contacts.find(ticket.contact_id)
    Company.where(account_id: ticket.account_id).find(contact.company_id).id
  end
end
