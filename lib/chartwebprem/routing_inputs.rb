# External publishers write versioned, signed observations with the normal
# configuration API. Bind the issuer, tenant, subject and payload together.
class Chartwebprem::RoutingInputs
  Conflict = Chartwebprem::RuntimePrimitives::ConflictError
  Invalid = Chartwebprem::RuntimePrimitives::ValidationError

  def initialize(ticket, now)
    @ticket = ticket
    @now = now
    @rows = Chartwebprem::StateRecord.where(tenant_id: ticket.account_id, feature_id: 'R21-F53', status: 'active')
  end

  def classification
    classification_data(fetch!('R38', "class.#{@ticket.id}"))
  end

  def classification_data(payload)
    raise Invalid unless payload.keys.sort == %w[expires_at language observed_at skills]

    check_period!(payload, 1.hour)

    payload
  end

  def shifts
    payload = fetch!('R18', "shifts.#{@ticket.inbox_id}")
    raise Invalid unless payload.keys.sort == %w[expires_at observed_at shifts]

    check_period!(payload, 1.day)

    shifts = payload['shifts']
    raise Invalid unless shifts.is_a?(Array) && shifts.size <= 100

    shifts.filter_map { |shift| active_user(shift) }.uniq
  end

  def older_in_queue?(inbox, language)
    previous = inbox.conversations.open.unassigned.where(account_id: @ticket.account_id)
                    .where('(conversations.created_at, conversations.id) < (?, ?)', @ticket.created_at, @ticket.id)
    @rows.where(entity_key: previous.select("CONCAT('class.', conversations.id)"))
         .where("LOWER(payload->'data'->>'language') = ?", language)
         .where("payload->'data'->>'expires_at' > ?", @now.utc.iso8601)
         .find_each(batch_size: 25).any? { |row| eligible_predecessor?(row) }
  end

  private

  def check_period!(payload, limit)
    start = timestamp(payload['observed_at'])
    stop = timestamp(payload['expires_at'])
    raise Conflict unless start <= @now && @now < stop && stop - start <= limit
  end

  def eligible_predecessor?(row)
    classification_data(verify!('R38', row.entity_key, row.payload))
    true
  rescue Invalid, Conflict
    Rails.logger.warn("Ignoring invalid routing observation id=#{row.id}")
    false
  end

  def active_user(row)
    raise Invalid unless row.is_a?(Hash) && row.keys.sort == %w[finish start user_id]

    id = row.fetch('user_id')
    start = timestamp(row['start'])
    stop = timestamp(row['finish'])
    raise Invalid unless start < stop && id.is_a?(Integer) && id.positive?

    id if (start...stop).cover?(@now)
  end

  def timestamp(value)
    raise Invalid unless value.is_a?(String)

    time = Time.iso8601(value)
    raise Invalid unless time.utc.iso8601 == value

    time
  rescue ArgumentError
    raise Invalid
  end

  def fetch!(issuer, key)
    verify!(issuer, key, @rows.lock.find_by!(entity_key: key).payload)
  end

  def verify!(issuer, key, payload)
    secret = ENV.fetch("CHARTWEBPREM_#{issuer}_ROUTING_KEY", '')
    raise Chartwebprem::CompositionRoot::MissingSecret if secret.strip.bytesize < 32

    raise Invalid unless payload.is_a?(Hash) && payload.keys.sort == %w[data signature]

    data = payload['data']
    raise Invalid unless data.is_a?(Hash) && payload['signature'].is_a?(String)

    input = JSON.generate([issuer, @ticket.account_id, key, canonical(data)])
    expected = Chartwebprem::RuntimePrimitives.hmac_sha256(secret, input)
    raise Conflict unless Chartwebprem::AuthGuard.secure_compare(expected, payload['signature'])

    data
  end

  def canonical(value)
    case value
    when Hash then value.sort.to_h.transform_values { |child| canonical(child) }
    when Array then value.map { |child| canonical(child) }
    else value
    end
  end
end
