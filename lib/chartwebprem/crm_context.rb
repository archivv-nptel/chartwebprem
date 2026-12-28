# R26 owns the facts. Local profile fields are never a substitute for an
# attested snapshot, even when the administrator created the policy.
class Chartwebprem::CrmContext
  include Chartwebprem::RuntimePrimitives
  VERIFIED = ActiveSupport::Cache::MemoryStore.new(size: 4.megabytes, expires_in: 1.minute)
  FEATURE = 'R21-F05'.freeze
  FACTS = %w[tier lifecycle currency annual_revenue_minor].freeze
  KEYS = %w[schema_version tenant_id company_id profile_id observed_at facts].freeze

  def initialize(member, repo)
    @member = member
    @account = member.account
    @repo = repo
    @service = Chartwebprem::Batch1::F05CrmSidebar.new(repo: repo)
  end

  def publish(body, signature, key)
    signed = verify!(body, signature)
    company = Company.where(account_id: @account.id).find(signed.fetch('company_id'))
    payload = { 'company' => company.id, 'document' => body, 'attestation' => signature }
    @account.with_lock do
      check_policy!(company, signed)
      previous = latest(company)
      reject_regression!(previous, signed, body) if previous
      row = @repo.create_state(tenant_id: @account.id, actor_id: @member.user_id, feature_id: FEATURE,
                               entity_key: 'r26', payload: payload, idempotency_key: publication_key(body, key))
      row.slice(:id, :replayed)
    end
  end

  def read(ticket)
    raise NotFoundError unless ticket.account_id == @account.id

    company = company_for(ticket)
    row = latest(company)
    raise NotFoundError unless row

    verify_publisher!(row)

    data = verify!(row.fetch(:payload).fetch('document'), row[:payload]['attestation'])
    raise ForbiddenError unless data['company_id'] == company.id

    decision = check_policy!(company, data)
    { company: company.name, observed_at: data['observed_at'], facts: visible_facts(data['facts'], decision) }
  end

  private

  def company_for(ticket)
    contact = @account.contacts.find(ticket.contact_id)
    Company.where(account_id: @account.id).find(contact.company_id)
  end

  def verify_publisher!(row)
    raise ForbiddenError unless row[:created_by] == ENV['CHARTWEBPREM_R26_PUBLISHER_ID']
    raise ForbiddenError unless @account.account_users.administrator.exists?(user_id: row[:created_by])
  end

  def publication_key(body, key)
    digest = Digest::SHA256.hexdigest(body)
    raise ValidationError unless key == digest

    "r26-#{digest}"
  end

  def latest(company)
    @repo.list_states(tenant_id: @account.id, feature_id: FEATURE, limit: 1, filter: { 'company' => company.id }).first
  end

  def reject_regression!(previous, data, body)
    old = previous.fetch(:payload).fetch('document')
    return if body == old

    raise ConflictError unless data['observed_at'] > JSON.parse(old).fetch('observed_at')
  end

  def check_policy!(company, data)
    @service.authorize_context(tenant_id: @account.id, actor_id: @member.user_id, id: data.fetch('profile_id'),
                               account_ref: "company:#{company.id}", context: data.fetch('facts').merge('role' => @member.role))
  end

  def visible_facts(facts, decision)
    decision.fetch(:matched_rules).reduce(facts) do |visible, rule|
      next visible unless rule['action'] == 'redact'

      FACTS.include?(rule['value']) ? visible.except(rule['value']) : {}
    end
  end

  def verify_signature!(body, signature)
    key = public_key
    digest = Digest::SHA256.hexdigest([key.public_to_der, signature.to_s, body].map { |item| Digest::SHA256.hexdigest(item) }.join)
    VERIFIED.fetch(digest) do
      raise ForbiddenError unless key.verify(nil, Base64.strict_decode64(signature.to_s), body)

      true
    end
  end

  def verify!(body, signature)
    verify_signature!(body, signature)
    data = JSON.parse(body)
    raise ValidationError unless data.is_a?(Hash) && data.keys.sort == KEYS.sort && data['schema_version'].eql?(1)
    raise ForbiddenError unless data['tenant_id'].eql?(@account.id)

    validate_subject!(data)
    validate_facts!(data['facts'])
    data
  rescue ArgumentError, OpenSSL::PKey::PKeyError, JSON::ParserError
    raise ForbiddenError
  end

  def public_key
    pem = ENV.fetch('CHARTWEBPREM_R26_PUBLIC_KEY', '')
    raise CircuitOpenError unless pem.start_with?('-----BEGIN PUBLIC KEY-----')

    key = OpenSSL::PKey.read(pem)
    raise CircuitOpenError unless key.oid == 'ED25519'

    key
  rescue OpenSSL::PKey::PKeyError
    raise CircuitOpenError
  end

  def validate_subject!(data)
    raise ValidationError unless data['company_id'].is_a?(Integer) && data['company_id'].between?(1, (2**63) - 1)
    raise ValidationError unless data['profile_id'].to_s.match?(/\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/)

    observed = data['observed_at']
    raise ValidationError unless observed.is_a?(Integer)
    raise ConflictError unless observed.between?(5.minutes.ago.to_i, Time.current.to_i)
  end

  def validate_facts!(facts)
    raise ValidationError unless facts.is_a?(Hash) && facts.keys.sort == FACTS.sort

    validate_amount!(facts)
    raise ValidationError unless facts.values_at('tier', 'lifecycle').all? { |v| v.is_a?(String) && v.match?(/\A[[:alnum:]_-]{1,48}\z/) }
  end

  def validate_amount!(facts)
    raise ValidationError unless facts['currency'].to_s.match?(/\A[A-Z]{3}\z/)
    raise ValidationError unless facts['annual_revenue_minor'].is_a?(Integer) && facts['annual_revenue_minor'].between?(0, 9_007_199_254_740_991)
  end
end
