require 'stripe'

# Translate only verified provider events. Never persist Stripe's raw payload,
# customer contact fields, a bearer credential or a browser-supplied tariff.
class Chartwebprem::BillingDelivery
  include Chartwebprem::RuntimePrimitives

  CONTRACT = 'contracts.telemetry.otel.v1'.freeze
  FIELDS = %w[contract customer event_id meter occurred_at tenant_id units].freeze
  METERS = %w[accepted_operation resolved_conversation].freeze
  SUBSCRIPTIONS = %w[customer.subscription.created customer.subscription.updated customer.subscription.deleted].freeze
  INVOICES = %w[invoice.created invoice.finalized invoice.paid invoice.updated invoice.voided invoice.payment_failed].freeze
  CREDITS = %w[credit_note.created credit_note.updated credit_note.voided].freeze

  def stripe(raw, signature)
    event = verified_event(raw, signature)
    object = event.fetch('data').fetch('object')
    raise ValidationError unless object.is_a?(Hash)

    normalized = normalize(event.fetch('type'), object)
    return unless normalized

    normalized.merge(customer: identifier(object['customer'], 'cus'), occurred_at: timestamp(event['created']),
                     provider_event: "stripe:#{identifier(event['id'], 'evt')}", units: 0)
  rescue Stripe::SignatureVerificationError
    raise ForbiddenError
  rescue JSON::ParserError, KeyError, TypeError, NoMethodError, ArgumentError
    raise ValidationError
  end

  def telemetry(raw, sent_at, signature)
    authenticate(raw, sent_at, signature)
    data = JSON.parse(raw)
    validate_telemetry(data)
    { tenant_id: data['tenant_id'], customer: identifier(data['customer'], 'cus'), kind: 'usage',
      provider_event: "r07:#{data['tenant_id']}:#{data['event_id']}", resource: data['meter'],
      occurred_at: timestamp(data['occurred_at']), units: data['units'], details: { 'contract' => CONTRACT } }
  rescue JSON::ParserError
    raise ValidationError
  end

  private

  def single_item(object)
    items = object.fetch('items').fetch('data')
    raise ValidationError unless items.is_a?(Array) && items.size == 1 && items.first.is_a?(Hash) && !object.dig('items', 'has_more')

    items.first
  end

  def validate_telemetry(data)
    raise ValidationError unless data.is_a?(Hash) && data.keys.sort == FIELDS
    raise ValidationError unless data['contract'] == CONTRACT && METERS.include?(data['meter'])
    raise ValidationError unless integer_between?(data['units'], 1, 1_000_000)
    raise ValidationError unless integer_between?(data['tenant_id'], 1, 2_147_483_647)

    validate_event_key(data.fetch('event_id'))
  end

  def validate_event_key(key)
    raise ValidationError unless key.is_a?(String) && key.match?(/\A[a-zA-Z0-9_-]{1,100}\z/)
  end

  def verified_event(raw, signature)
    secret = ENV.fetch('CHARTWEBPREM_STRIPE_WEBHOOK_SECRET', '')
    raise CircuitOpenError if secret.strip.bytesize < 32

    Stripe::Webhook.construct_event(raw, signature.to_s, secret, tolerance: 300)
    event = JSON.parse(raw)
    raise ValidationError unless event.is_a?(Hash) && event['object'] == 'event'
    raise ForbiddenError unless event['livemode'] == (ENV.fetch('CHARTWEBPREM_STRIPE_LIVE', 'false') == 'true')

    event
  end

  def integer_between?(value, minimum, maximum)
    value.is_a?(Integer) && value.between?(minimum, maximum)
  end

  def authenticate(raw, sent_at, signature)
    secret = ENV.fetch('CHARTWEBPREM_R07_METER_SECRET', '')
    raise CircuitOpenError if secret.strip.bytesize < 32
    raise ForbiddenError unless sent_at.to_s.match?(/\A[0-9]{10}\z/) && (Time.current.to_i - sent_at.to_i).abs <= 300

    expected = Chartwebprem::RuntimePrimitives.hmac_sha256(secret, "#{sent_at}.#{raw}")
    raise ForbiddenError unless ActiveSupport::SecurityUtils.secure_compare(expected, signature.to_s)
  end

  def normalize(type, object)
    return subscription(type, object) if SUBSCRIPTIONS.include?(type)
    return invoice(object) if INVOICES.include?(type)
    return credit(object) if CREDITS.include?(type)

    nil
  end

  def identifier(id, prefix)
    raise ValidationError unless id.is_a?(String) && id.match?(/\A#{prefix}_[a-zA-Z0-9]{1,100}\z/)

    id
  end

  def timestamp(value)
    raise ValidationError unless value.is_a?(Integer) && value.between?(1, Time.current.to_i + 300)

    Time.at(value).utc
  end

  def subscription(type, object)
    raise ValidationError unless object['object'] == 'subscription'

    status = type == 'customer.subscription.deleted' ? 'canceled' : object.fetch('status')
    raise ValidationError unless status.is_a?(String) && status.match?(/\A[a-z_]{1,40}\z/)

    details = { 'status' => status, 'started' => timestamp(object['created']).to_i }
    details.merge!(period(object)) if %w[active trialing].include?(status)
    { kind: 'subscription', resource: identifier(object['id'], 'sub'), details: details }
  end

  def period(object)
    item = single_item(object)
    start = item['current_period_start'] || object['current_period_start']
    finish = item['current_period_end'] || object['current_period_end']
    raise ValidationError unless start.is_a?(Integer) && finish.is_a?(Integer) && finish.between?(start + 1, start + 370.days.to_i)

    { 'from' => timestamp(start).to_i, 'until' => finish, 'price' => identifier(item.dig('price', 'id'), 'price') }
  end

  def amount(value)
    raise ValidationError unless value.is_a?(Integer) && value.between?(0, 10**13)

    value
  end

  def currency(object)
    value = object.fetch('currency')
    raise ValidationError unless value.is_a?(String) && value.match?(/\A[a-z]{3}\z/)

    value
  end

  def invoice(object)
    raise ValidationError unless object['object'] == 'invoice' && %w[draft open paid void uncollectible].include?(object['status'])

    details = { 'status' => object['status'], 'currency' => currency(object), 'total' => amount(object['total']),
                'paid' => amount(object['amount_paid']) }
    { kind: 'invoice', resource: identifier(object['id'], 'in'), details: details }
  end

  def credit(object)
    raise ValidationError unless object['object'] == 'credit_note' && %w[issued void].include?(object['status'])

    details = { 'invoice' => identifier(object['invoice'], 'in'), 'amount' => amount(object['amount']),
                'currency' => currency(object), 'status' => object['status'] }
    { kind: 'credit', resource: identifier(object['id'], 'cn'), details: details }
  end
end
