require 'rails_helper'

RSpec.describe 'Billing operations', type: :request do
  let(:secret) { SecureRandom.hex(36) }
  let(:meter) { SecureRandom.hex(36) }
  let(:account) { create(:account, custom_attributes: { 'stripe_customer_id' => 'cus_Cloud' }) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:headers) { admin.create_new_auth_token.merge('Idempotency-Key' => 'session-1') }
  let(:now) { Time.current.to_i }
  let(:base) { '/api/v2/chartwebprem/billing-entitlements/billing' }
  let(:path) { "#{base}?account_id=#{account.id}" }
  let(:invoice) { { id: 'in_A', object: 'invoice', customer: 'cus_Cloud', status: 'paid', total: 550, amount_paid: 550, currency: 'usd' } }
  let(:subscription) do
    { id: 'sub_A', object: 'subscription', customer: 'cus_Cloud', status: 'active', created: now - 7000,
      current_period_start: now - 3000, current_period_end: now + 3000, items: { data: [{ price: { id: 'price_T' } }] } }
  end
  let(:usage) do
    { contract: 'contracts.telemetry.otel.v1', meter: 'accepted_operation', customer: 'cus_Cloud', event_id: 'accepted-1',
      tenant_id: account.id, units: 3, occurred_at: now }
  end

  around do |example|
    with_modified_env('CHARTWEBPREM_STRIPE_WEBHOOK_SECRET' => secret, 'CHARTWEBPREM_R07_METER_SECRET' => meter,
                      'CHARTWEBPREM_STRIPE_LIVE' => 'false', 'CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32),
                      'CHARTWEBPREM_STRIPE_PRO_PRICE' => 'price_T') { example.run }
  end

  before { account }

  def stripe(type, object, id: 'evt_demo', at: now, **options)
    signed = options.fetch(:signed, now)
    raw = { id: id, object: 'event', livemode: false, created: at, type: type, data: { object: object } }.to_json
    digest = OpenSSL::HMAC.hexdigest('SHA256', options.fetch(:key, secret), "#{signed}.#{raw}")
    post "#{base}/stripe", params: raw, headers: { 'CONTENT_TYPE' => 'application/json', 'Stripe-Signature' => "t=#{signed},v1=#{digest}" }
  end

  def accept_usage(payload = usage, key: meter, time: now)
    value = payload.to_json
    digest = OpenSSL::HMAC.hexdigest('SHA256', key, "#{time}.#{value}")
    post "#{base}/telemetry", params: value,
                              headers: { 'CONTENT_TYPE' => 'application/json', 'X-R07-Timestamp' => time.to_s, 'X-R07-Signature' => digest }
  end

  it 'keeps a cancellation terminal when a delayed update and duplicate invoice arrive' do
    stripe('customer.subscription.deleted', subscription, id: 'evt_cancel')
    expect(response).to have_http_status(:created)
    stripe('customer.subscription.updated', subscription, id: 'evt_delayed', at: now - 30)
    stripe('invoice.paid', invoice)
    expect(response).to have_http_status(:created)
    stripe('invoice.paid', invoice)
    expect(response.parsed_body['replayed']).to be(true)
    get path, headers: headers
    expect(response.headers['Cache-Control']).to include('no-store')
    expect(response.parsed_body.dig('plan', 'status')).to eq('canceled')
    expect(response.parsed_body['invoices'].size).to eq(1)
    expect(response.parsed_body['units']).to eq(0)
  end

  it 'rejects forged, expired, unbound and malformed deliveries' do
    stripe('invoice.paid', invoice, key: 'wrong')
    expect(response).to have_http_status(:forbidden)
    stripe('invoice.paid', invoice, signed: now - 400)
    expect(response).to have_http_status(:forbidden)
    stripe('invoice.paid', invoice.merge(customer: 'cus_Void'))
    expect(response).to have_http_status(:not_found)
    stripe('invoice.paid', invoice.merge(currency: 'xxx1'))
    expect(response).to have_http_status(:bad_request)
    stripe('customer.subscription.updated', subscription.merge(items: { data: [] }))
    expect(response).to have_http_status(:bad_request)
    expect(Chartwebprem::BillingReceipt.count).to eq(0)
  end

  it 'honors signed credit notes without treating them as negative usage' do
    stripe('invoice.paid', invoice)
    note = { id: 'cn_1', object: 'credit_note', customer: 'cus_Cloud', invoice: 'in_A', amount: 50, currency: 'usd', status: 'issued' }
    stripe('credit_note.created', note, id: 'evt_credit')
    expect(response).to have_http_status(:created)
    get path, headers: headers
    expect(response.parsed_body['invoices'].sole['adjusted_total']).to eq(500)
    expect(response.parsed_body['units']).to eq(0)
  end

  it 'deduplicates exact usage and refuses changed units, stale signatures or an injected account' do
    accept_usage
    expect(response).to have_http_status(:created)
    accept_usage
    expect(response.parsed_body['replayed']).to be(true)
    accept_usage(usage.merge(units: 4))
    expect(response).to have_http_status(:conflict)
    accept_usage(usage.merge(tenant_id: account.id + 1))
    expect(response).to have_http_status(:not_found)
    accept_usage(usage, time: now - 600)
    expect(response).to have_http_status(:forbidden)
    [usage.merge(units: '3'), usage.merge(extra: true), usage.merge(units: 0)].each do |invalid|
      accept_usage(invalid)
      expect(response).to have_http_status(:bad_request)
    end
    get path, headers: headers
    expect(response.parsed_body['units']).to eq(3)
  end

  it 'denies foreign accounts, duplicate bindings and stale role grants on both paths' do
    other = create(:account)
    get "#{base}?account_id=#{other.id}", headers: headers
    expect(response).to have_http_status(:unauthorized).or have_http_status(:forbidden)
    stripe('customer.subscription.created', subscription)
    get "/api/v2/chartwebprem/stripe-usage-metering-self-serve-billing/billing?account_id=#{account.id}", headers: headers
    expect(response.parsed_body.dig('plan', 'tier')).to eq('pro')
    other.update!(custom_attributes: { 'stripe_customer_id' => 'cus_Cloud' })
    get path, headers: headers
    expect(response).to have_http_status(:not_found)
    admin.account_users.find_by!(account: account).update!(role: :agent)
    get path, headers: headers
    expect(response).to have_http_status(:forbidden)
  end

  it 'streams scoped checksums, never raw credentials or payment data' do
    accept_usage
    get "#{base}/stream?account_id=#{account.id}", headers: headers
    expect(response.media_type).to eq('text/event-stream')
    expect(response.body).to include('billing.receipt', 'checksum', 'com.meridian.r21.stripe_usage_metering_self_serve_billing.v1')
    expect(response.body).not_to include('cus_Cloud', 'accepted-1')
    get "#{base}/stream?account_id=#{account.id}", headers: headers.merge('Last-Event-ID' => 'bogus')
    expect(response).to have_http_status(:bad_request)
  end

  it 'blocks writes and leaves a read-only statement during a provider outage' do
    registry = Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
    registry.set(account.id, true)
    accept_usage
    expect(response).to have_http_status(:service_unavailable)
    get path, headers: headers
    expect(response.parsed_body).to include('degraded' => true, 'portal_available' => false)
    allow(Redis::Alfred).to receive(:with).and_raise(Redis::BaseError)
    accept_usage
    expect(response).to have_http_status(:service_unavailable)
    expect(Chartwebprem::BillingReceipt.count).to eq(0)
  ensure
    registry.set(account.id, false)
  end

  it 'rejects injected customer IDs or prices on the portal endpoint' do
    post "#{base}/portal?account_id=#{account.id}", params: { schema_version: 1, customer: 'cus_Other' }, headers: headers, as: :json
    expect(response).to have_http_status(:bad_request)
    with_modified_env('CHARTWEBPREM_STRIPE_API_KEY' => nil) do
      post "#{base}/portal?account_id=#{account.id}", params: { schema_version: 1 }, headers: headers, as: :json
      expect(response).to have_http_status(:service_unavailable)
    end
  end

  it 'posts to the official portal service with a trusted customer and validates the returned origin' do
    with_modified_env('CHARTWEBPREM_STRIPE_API_KEY' => SecureRandom.hex(32), 'FRONTEND_URL' => 'https://app.example.test') do
      endpoint = 'https://api.stripe.com/v1/billing_portal/sessions'
      request = stub_request(:post, endpoint).with(body: hash_including('customer' => 'cus_Cloud'))
      request.to_return(status: 200, body: { object: 'billing_portal.session', url: 'https://billing.stripe.com/p/session/test' }.to_json,
                        headers: { 'Content-Type' => 'application/json' })
      post "#{base}/portal?account_id=#{account.id}", params: { schema_version: 1 }, headers: headers, as: :json
      expect(response.parsed_body['url']).to eq('https://billing.stripe.com/p/session/test')
      expect(request).to have_been_requested.once
    end
  end

  it 'returns a retryable limit and accepts worker redelivery once after the bucket recovers' do
    key = "chartwebprem:rate:billing:#{account.id}"
    Redis::Alfred.with { |redis| redis.hset(key, 'balance', 0, 'time', 5.seconds.from_now.to_f) }
    accept_usage
    expect(response).to have_http_status(:too_many_requests)
    expect(response.headers['Retry-After']).to eq('1')
    expect(Chartwebprem::BillingReceipt.count).to eq(0)
    Redis::Alfred.delete(key)
    accept_usage
    expect(response).to have_http_status(:created)
    accept_usage
    expect(response).to have_http_status(:ok)
    expect(Chartwebprem::BillingReceipt.sum(:units)).to eq(3)
  ensure
    Redis::Alfred.delete(key)
  end

  it 'fails closed across live/test mode, unknown contract, unconfigured secrets and forged metering' do
    with_modified_env('CHARTWEBPREM_STRIPE_LIVE' => 'true') do
      stripe('invoice.paid', invoice)
      expect(response).to have_http_status(:forbidden)
    end
    accept_usage(usage.merge(contract: 'contracts.telemetry.otel.v2'))
    expect(response).to have_http_status(:bad_request)
    accept_usage(usage, key: 'forged')
    expect(response).to have_http_status(:forbidden)
    with_modified_env('CHARTWEBPREM_R07_METER_SECRET' => nil) do
      accept_usage
      expect(response).to have_http_status(:service_unavailable)
    end
    stripe('customer.updated', { object: 'customer' })
    expect(response).to have_http_status(:no_content)
    expect(Chartwebprem::BillingReceipt.count).to eq(0)
  end

  it 'does not forward untrusted portal links to the administrator' do
    with_modified_env('CHARTWEBPREM_STRIPE_API_KEY' => SecureRandom.hex(32), 'FRONTEND_URL' => 'https://app.example.test') do
      stub_request(:post, 'https://api.stripe.com/v1/billing_portal/sessions')
        .to_return(status: 200, body: { object: 'billing_portal.session', url: 'https://billing.stripe.com.example.com/p' }.to_json,
                   headers: { 'Content-Type' => 'application/json' })
      post "#{base}/portal?account_id=#{account.id}", params: { schema_version: 1 }, headers: headers, as: :json
      expect(response).to have_http_status(:service_unavailable)
      expect(response.body).not_to include('example.com')
    end
  end
end
