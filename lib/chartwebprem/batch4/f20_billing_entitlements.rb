class Chartwebprem::Batch4::F20BillingEntitlements
  include Chartwebprem::RuntimePrimitives
  FEATURE_ID = 'R21-F20'.freeze
  ENTITY_KEY = 'chartwebprem_billing_entitlements_f20'.freeze
  EVENT_TYPE = 'com.meridian.r21.stripe_usage_metering_self_serve_billing.v1'.freeze
  CONTRACT_VERSION = Chartwebprem::BillingDelivery::CONTRACT
  PLAN_QUOTAS = { 'free' => 1000, 'pro' => 50_000, 'enterprise' => 1_000_000 }.freeze

  def initialize(account:, user:, repo:)
    @account = account
    @user = user
    @repo = repo
    @inbox = Chartwebprem::BillingInbox.new
    @customer = account.custom_attributes&.fetch('stripe_customer_id', nil)
    @rows = Chartwebprem::BillingReceipt.where(tenant_id: account.id, customer: @customer)
  end

  def overview
    authorize!
    window = entitlement
    usage = @rows.where(kind: 'usage', occurred_at: window.fetch('from')...window.fetch('until')).group(:resource).sum(:units)
    degraded = TenantDegradedRegistry.new.degraded?(@account.id)
    { plan: window, usage: usage, units: usage.values.sum, overage_units: [usage.values.sum - window.fetch('quota'), 0].max,
      invoices: Chartwebprem::BillingStatement.new(@rows, @inbox).invoices, degraded: degraded,
      portal_available: @customer.present? && !degraded && ENV['CHARTWEBPREM_STRIPE_API_KEY'].present?, contract: CONTRACT_VERSION }
  end

  def stream(cursor)
    authorize!
    raise ValidationError unless cursor.match?(/\A\d{1,18}\z/)

    @rows.where('id > ?', cursor.to_i).order(:id).limit(50).map do |row|
      event = Chartwebprem::RuntimePrimitives.cloud_event(type: EVENT_TYPE, source: '/api/v2/chartwebprem/billing-entitlements',
                                                          subject: row.id, tenant_id: @account.id,
                                                          data: { kind: @inbox.verified(row).kind, checksum: row.signature })
      event['time'] = row.created_at.utc.iso8601
      event['id'] = "billing-#{row.id}"
      Chartwebprem::RuntimePrimitives.format_sse(event: 'billing.receipt', data: event, id: row.id.to_s)
    end
  end

  def portal(key)
    authorize!
    raise NotFoundError if @customer.blank?
    raise CircuitOpenError if TenantDegradedRegistry.new.degraded?(@account.id)

    Chartwebprem::BillingPortal.new.open(@customer, @account.id, @user.id, key)
  end

  private

  def authorize!
    @repo.check_actor!(@account.id, @user.id)
    return if @customer.blank?

    raise NotFoundError unless Chartwebprem::BillingInbox.bound_account!(@customer).id == @account.id
  end

  def entitlement
    now = Time.current.utc
    return free_plan(now) if @customer.blank?

    scope = @rows.where(kind: 'subscription')
    version = scope.maximum(:id)
    return free_plan(now) unless version

    key = cache_key(version)
    cached = cached_plan(key, now)
    return cached if cached

    plan = resolve(scope, now)
    seconds = [(Time.iso8601(plan.fetch('until')) - now).floor, 60].min
    return plan if plan['status'] == 'outside_period'

    Redis::Alfred.setex(key, encode(plan, key), seconds) if seconds.positive?
    plan
  end

  def cache_key(version)
    settings = [@customer, version, ENV.fetch('CHARTWEBPREM_STRIPE_PRO_PRICE', nil), ENV.fetch('CHARTWEBPREM_STRIPE_ENTERPRISE_PRICE', nil)]
    "cw:billing:#{@account.id}:#{Digest::SHA256.hexdigest(settings.to_json)}"
  end

  def cached_plan(key, now)
    cached = Redis::Alfred.get(key)
    return unless cached

    data = decode(cached, key)
    data if Time.iso8601(data.fetch('from')) <= now && now < Time.iso8601(data.fetch('until'))
  end

  def encode(plan, key)
    payload = plan.to_json
    [payload, Chartwebprem::RuntimePrimitives.hmac_sha256(Chartwebprem::CompositionRoot.signing_secret!, [key, payload])].to_json
  end

  def decode(cached, key)
    payload, signature = JSON.parse(cached)
    expected = Chartwebprem::RuntimePrimitives.hmac_sha256(Chartwebprem::CompositionRoot.signing_secret!, [key, payload])
    raise ConflictError unless ActiveSupport::SecurityUtils.secure_compare(expected, signature.to_s)

    JSON.parse(payload)
  rescue JSON::ParserError, TypeError
    raise ConflictError
  end

  def current_subscription(scope)
    row = scope.order(Arel.sql("(details->>'started')::bigint DESC, resource DESC, (details->>'status' = 'canceled') DESC"))
               .order(occurred_at: :desc)
               .order(Arel.sql("(details->>'status' IN ('active', 'trialing')) ASC, provider_event DESC")).first
    @inbox.verified(row).details
  end

  def resolve(scope, now)
    data = current_subscription(scope)
    return free_plan(now, data.fetch('status')) unless %w[active trialing].include?(data['status'])
    return free_plan(now, 'outside_period') unless now.to_i.between?(data['from'], data['until'] - 1)

    tier = price_tier(data.fetch('price'))
    return free_plan(now, 'unmapped') if tier.nil?

    plan(tier, data['status'], Time.at(data['from']).utc, Time.at(data['until']).utc)
  end

  def price_tier(price)
    matches = %w[pro enterprise].select { |name| ENV["CHARTWEBPREM_STRIPE_#{name.upcase}_PRICE"] == price }
    matches.first if matches.one?
  end

  def free_plan(now, status = 'unsubscribed')
    plan('free', status, now.beginning_of_month, now.next_month.beginning_of_month)
  end

  def plan(tier, status, start, finish)
    { 'tier' => tier, 'status' => status, 'from' => start.iso8601, 'until' => finish.iso8601, 'quota' => PLAN_QUOTAS.fetch(tier) }
  end
end
