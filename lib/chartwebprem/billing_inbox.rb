class Chartwebprem::BillingInbox
  include Chartwebprem::RuntimePrimitives
  TABLE = Chartwebprem::BillingReceipt
  SIGNED = %i[tenant_id customer provider_event kind resource units].freeze

  def self.bound_account!(customer)
    raise NotFoundError unless customer.is_a?(String) && customer.match?(/\Acus_[a-zA-Z0-9]{1,100}\z/)

    matches = Account.where("custom_attributes->>'stripe_customer_id' = ?", customer).limit(2).to_a
    raise NotFoundError unless matches.one? && matches.first.active?

    matches.first
  end

  def initialize
    @signer = Chartwebprem::AuditSigner.new(current: Chartwebprem::CompositionRoot.signing_secret!,
                                            retired: Chartwebprem::CompositionRoot.retired_audit_keys!)
  end

  def accept(event)
    account = self.class.bound_account!(event.fetch(:customer))
    raise NotFoundError unless event.fetch(:tenant_id, account.id) == account.id

    check_capacity!(account.id)

    account.with_lock do
      raise NotFoundError unless self.class.bound_account!(event[:customer]).id == account.id

      save(event.merge(tenant_id: account.id))
    end
  rescue ActiveRecord::RecordNotUnique
    raise ConflictError
  end

  def verified(receipt)
    raise ConflictError unless @signer.valid?(digest(receipt), receipt.signature)

    receipt
  end

  private

  def check_capacity!(tenant)
    raise RateLimitError unless TenantRateLimiter.new.allow?("billing:#{tenant}")
    raise CircuitOpenError if TenantDegradedRegistry.new.degraded?(tenant)
  end

  def save(event)
    candidate = TABLE.new(event)
    prior = TABLE.find_by(provider_event: candidate.provider_event)
    if prior
      raise ConflictError unless digest(verified(prior)) == digest(candidate)

      return { id: prior.id, replayed: true }
    end

    candidate.signature = @signer.sign(digest(candidate))
    candidate.save!
    { id: candidate.id, replayed: false }
  end

  def digest(receipt)
    values = SIGNED.map { |field| receipt.public_send(field) }
    Digest::SHA256.hexdigest(['R21-F20', *values, receipt.occurred_at.to_i, receipt.details.sort].to_json)
  end
end
