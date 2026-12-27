class Chartwebprem::TicketOperation
  Invalid = Chartwebprem::RuntimePrimitives::ValidationError
  Conflict = Chartwebprem::RuntimePrimitives::ConflictError
  attr_reader :ticket, :configuration, :member, :now

  def initialize(ticket:, configuration:, member:)
    @ticket = ticket
    @configuration = configuration
    @member = member
    @now = Time.current.utc
    return if member.administrator? && member.account_id == ticket.account_id && member.account_id == configuration.tenant_id

    raise Pundit::NotAuthorizedError
  end

  def execute!(key)
    raise Conflict unless configuration.feature_id == self.class::FEATURE
    raise Invalid unless key.is_a?(String) && key.match?(/\A[!-~]{1,128}\z/)

    receipts = Chartwebprem::OperationReceipt.where(account_id: ticket.account_id, feature_id: self.class::FEATURE)
    request = identity
    existing = receipts.find_by(request_key: key)
    if existing
      raise Conflict unless request.all? { |name, value| existing[name] == value }

      return [existing, :ok]
    end

    result = evaluate
    record = receipts.create!(request.merge(request_key: key, effect_key: @effect_key, result: result))
    [record, :created]
  end

  private

  def identity
    { conversation_id: ticket.id, account_user_id: member.id, configuration_id: configuration.id, configuration_version: configuration.version }
  end

  def array(value, range)
    raise Invalid unless value.is_a?(Array) && range.cover?(value.size)

    value
  end

  def unique_effect!(*parts)
    @effect_key = Digest::SHA256.hexdigest(parts.to_json)
  end

  def settings(*keys)
    value = configuration.payload
    raise Invalid unless value.is_a?(Hash) && value.keys.sort == keys.sort

    value
  end

  def integer(value, range)
    raise Invalid unless value.is_a?(Integer) && range.cover?(value)

    value
  end

  def instant(value)
    raise Invalid unless value.is_a?(String) && value.match?(/\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ\z/)

    time = Time.iso8601(value)
    raise Invalid unless time.iso8601 == value

    time
  rescue ArgumentError
    raise Invalid
  end
end
