# frozen_string_literal: true

class Chartwebprem::Batch6::F27SsoScim
  include Chartwebprem::RuntimePrimitives

  FEATURE_ID = 'R21-F27'
  ENTITY_KEY = 'chartwebprem_enterprise_scim_sync_f27'
  EVENT_TYPE = 'com.meridian.r21.sso_saml_oidc_scim_immutable_audit_log.v1'
  CONTRACT = 'contracts.auth.rebac.grpc.v1'
  CHANGE_FEATURE = 'R21-F27.changes'
  IDENTIFIER = /\A[a-zA-Z0-9_.-]{1,128}\z/
  ROLES = %w[viewer editor auditor].freeze
  CRYPTO = Chartwebprem::RuntimePrimitives

  def initialize(account:, user:, repo:)
    @account = account
    @user = user
    @repo = repo
    @scope = { tenant_id: account.id, feature_id: FEATURE_ID }
  end

  def list
    @repo.list_states(**@scope, limit: 50).map { |row| present(row) }
  end

  def show(id)
    present(@repo.find_state(**@scope, id: id))
  end

  def bind(input, key)
    validate_provider!(input)
    attributes = identity(input)
    attributes.merge!(mapping(input.fetch('group_mappings')))
    digest = CRYPTO.sha256_hex(attributes)
    @account.with_lock do
      @repo.check_actor!(@account.id, @user.id)
      prior = @repo.replay_for(key, digest)
      next present(prior) if prior

      member = agent(attributes.fetch('user_id'))
      reject_duplicate!(attributes, member)
      payload = attributes.merge('membership_id' => member.id, 'active' => true, 'request_digest' => digest)
      row = @repo.create_state(**@scope, actor_id: @user.id, entity_key: "#{ENTITY_KEY}:#{member.id}", payload: payload, idempotency_key: key)
      publish(row, 'bound')
    end
  end

  def queue_change(id, expected, groups, key)
    ensure_enabled!
    input = { 'binding_id' => id, 'expected_version' => expected, 'groups' => mapping(groups).fetch('group_mappings') }
    requests = Chartwebprem::ScimRequests.new(@account, @user)
    requests.enqueue(input, key) do
      row = @repo.find_state(**@scope, id: id)
      raise ConflictError unless row[:version] == expected && row.dig(:payload, 'active')
      raise ConflictError unless agent(row.dig(:payload, 'user_id')).id == row.dig(:payload, 'membership_id')
    end
  end

  def change(id, expected, groups:)
    ensure_enabled!
    @account.with_lock do
      row = @repo.find_state(**@scope, id: id)
      data = row.fetch(:payload)
      raise ConflictError unless row[:version] == expected && data['active']

      member = agent(data.fetch('user_id'))
      raise ConflictError unless member.id == data.fetch('membership_id')

      replacement = groups.nil? ? revoked : mapping(groups)
      updated = @repo.update_state(**@scope, id: id, expected_version: expected, payload: data.merge(replacement))
      result = publish(updated, groups.nil? ? 'deprovisioned' : 'groups_changed')
      member.destroy! if groups.nil?
      result
    end
  end

  private

  def ensure_enabled!
    return if ENV['CHARTWEBPREM_SCIM_ENABLED'] == 'true' && Rails.cache.read("chartwebprem:#{FEATURE_ID}:#{@account.id}:degraded") != true

    raise CircuitOpenError
  end

  def validate_provider!(input)
    ensure_enabled!
    provider = input['provider']
    raise ValidationError unless %w[saml2 oidc].include?(provider)

    trusted = ENV.fetch("CHARTWEBPREM_SCIM_#{provider.upcase}_ISSUER_#{@account.id}", nil)
    raise CircuitOpenError if trusted.blank?
    raise ValidationError unless input['issuer'] == trusted && trusted.bytesize <= 512

    validate_issuer!(trusted)
  end

  def validate_issuer!(trusted)
    uri = URI.parse(trusted)
    raise ValidationError unless uri.is_a?(URI::HTTPS) && uri.host.present? && !uri.userinfo && !uri.fragment && !uri.query
  rescue URI::InvalidURIError
    raise ValidationError
  end

  def identity(input)
    uid = input['user_id']
    subject = input['external_id']
    raise ValidationError unless uid.is_a?(Integer) && uid.between?(1, 2_147_483_647)
    raise ValidationError unless subject.is_a?(String) && subject.match?(IDENTIFIER)

    digest = CRYPTO.sha256_hex(input.values_at('provider', 'issuer', 'external_id'))
    { 'user_id' => uid, 'provider' => input['provider'], 'issuer' => input['issuer'], 'subject_digest' => digest }
  end

  def mapping(groups)
    raise ValidationError unless groups.is_a?(Hash) && groups.size.between?(1, 100)
    raise ValidationError unless groups.all? { |group, role| valid_mapping?(group, role) }

    ordered = groups.sort.to_h
    tuples = ordered.map { |group, role| "tenant:#{@account.id}#role_#{role}@group:#{group}" }
    { 'group_mappings' => ordered, 'rebac_tuples' => tuples }
  end

  def valid_mapping?(group, role)
    group.is_a?(String) && group.match?(IDENTIFIER) && ROLES.include?(role)
  end

  def agent(uid)
    member = @account.account_users.lock.find_by(user_id: uid)
    raise NotFoundError unless member
    raise Pundit::NotAuthorizedError unless member.agent?

    member
  end

  def reject_duplicate!(attributes, member)
    raise ConflictError if bound?('subject_digest' => attributes['subject_digest']) || bound?('membership_id' => member.id)
  end

  def bound?(filter)
    @repo.list_states(**@scope, limit: 1, filter: filter.merge('active' => true)).any?
  end

  def revoked
    { 'active' => false, 'group_mappings' => {}, 'rebac_tuples' => [] }
  end

  # Keep the exact publication and the signed change digest in the same
  # PostgreSQL transaction as the membership. A retry cannot reapply a change.
  def publish(row, operation)
    key = "#{row[:id]}:#{row[:version]}"
    data = row[:payload].slice('membership_id', 'user_id', 'subject_digest', 'provider', 'active', 'rebac_tuples')
    data.merge!('action' => operation, 'version' => row[:version], 'contract' => CONTRACT)
    event = CRYPTO.cloud_event(type: EVENT_TYPE, source: '/api/v2/chartwebprem/sso-scim', subject: row[:id],
                               tenant_id: @account.id, data: data).merge('id' => key)
    changes.create_state(tenant_id: @account.id, feature_id: CHANGE_FEATURE, actor_id: @user.id,
                         entity_key: "scim:#{row[:id]}", payload: event, idempotency_key: key)
    present(row)
  end

  def changes
    @changes ||= Chartwebprem::Persistence::DomainRepository.new(account: @account, user: @user, feature: CHANGE_FEATURE,
                                                                 signing_secret: Chartwebprem::CompositionRoot.signing_secret!)
  end

  def present(row)
    fields = %w[user_id provider issuer group_mappings rebac_tuples active]
    row.slice(:id, :version, :replayed, :updated_at).merge(row[:payload].slice(*fields))
  end
end
