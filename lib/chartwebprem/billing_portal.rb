require 'stripe'

class Chartwebprem::BillingPortal
  include Chartwebprem::RuntimePrimitives

  def open(customer, tenant, actor, key)
    bucket = "billing-portal:#{tenant}"
    breaker = TenantCircuitBreaker.new
    raise CircuitOpenError if breaker.open?(bucket)

    token = Digest::SHA256.hexdigest(['R21-F20', customer, tenant, actor, key].to_json)
    session = provider.create({ customer: customer, return_url: return_url(tenant) }, { idempotency_key: token })
    url = URI.parse(session.url.to_s)
    raise CircuitOpenError unless url.is_a?(URI::HTTPS) && url.host == 'billing.stripe.com' && url.port == 443 && url.userinfo.nil?

    breaker.record_success(bucket)
    { url: url.to_s }
  rescue Stripe::StripeError, URI::InvalidURIError, KeyError
    breaker.record_failure(bucket)
    raise CircuitOpenError
  end

  private

  def return_url(tenant)
    origin = URI.parse(ENV.fetch('FRONTEND_URL'))
    raise CircuitOpenError unless origin.is_a?(URI::HTTPS) && origin.host.present? && origin.userinfo.nil?

    URI.join(origin.to_s, "/app/accounts/#{tenant}/chartwebprem/batch-4").to_s
  end

  def provider
    secret = ENV.fetch('CHARTWEBPREM_STRIPE_API_KEY')
    raise CircuitOpenError if secret.blank?

    requestor = Stripe::APIRequestor.new(api_key: secret, open_timeout: 1.5, read_timeout: 5, write_timeout: 5, max_network_retries: 3)
    Stripe::BillingPortal::SessionService.new(requestor)
  end
end
