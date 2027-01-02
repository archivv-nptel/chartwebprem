# frozen_string_literal: true

class Chartwebprem::Batch7::F33I18nCompliance
  include Chartwebprem::RuntimePrimitives

  FEATURE_ID = 'R21-F33'
  EVENT = 'com.meridian.r21.full_i18n_rtl_regional_compliance_pack.v1'
  ENTITY = 'chartwebprem_i18n_override_bundles_f33'

  def initialize(repo:, account:, user:)
    @repo = repo
    @account = account
    @user = user
    @scope = { tenant_id: account.id, feature_id: FEATURE_ID }
  end

  def index
    rows = @repo.list_states(**@scope, limit: 50, filter: { owner: @user.id.to_s })
    { items: rows.map { |row| present(row) }, actor_id: @user.id }
  end

  def create(input, key)
    payload = normalize(input).merge('owner' => @user.id.to_s)
    digest = Digest::SHA256.hexdigest(JSON.generate(payload.sort))
    @account.with_lock do
      prior = @repo.replay_for(key, digest)
      next present(prior).merge(replayed: true) if prior

      ensure_unique!(payload)
      payload['request_digest'] = digest
      row = @repo.create_state(**@scope, actor_id: @user.id, entity_key: ENTITY, payload: payload, idempotency_key: key)
      present(row).merge(replayed: false)
    end
  end

  def update(id, version, input)
    raise ValidationError unless [true, false].include?(input.fetch('consent'))

    @account.with_lock do
      row = owned(id, version)
      present(@repo.update_state(**@scope, id: id, expected_version: version, payload: row[:payload].merge(input)))
    end
  end

  def remove(id, version)
    @account.with_lock do
      owned(id, version)
      @repo.delete_state(**@scope, id: id, expected_version: version)
    end
  end

  def export_thread(id, version, data)
    @account.with_lock do
      policy = owned(id, version)[:payload]
      raise NotFoundError unless policy['consent']

      ticket = conversation(data['conversation_id'])
      cutoff = policy.fetch('retention_days').days.ago
      messages = visible_messages(ticket, cutoff)
      { locale: policy['locale'], direction: policy['direction'], region: policy['region'], conversation_id: ticket.display_id,
        labels: policy.fetch('messages'), retention_days: policy.fetch('retention_days'), entries: messages.map { |body| redact(body.to_s) } }
    end
  end

  private

  def visible_messages(ticket, cutoff)
    ticket.messages.where(private: false, message_type: %i[incoming outgoing]).where(created_at: cutoff..)
          .reorder(id: :desc).limit(100).pluck(:content).reverse
  end

  def ensure_unique!(data)
    filter = data.slice('owner', 'locale')
    raise ConflictError if @repo.list_states(**@scope, limit: 1, filter: filter).any?
  end

  def owned(id, version)
    row = @repo.find_state(**@scope, id: id)
    raise NotFoundError unless row[:created_by] == @user.id.to_s
    raise ConflictError unless row[:version] == version

    row
  end

  def conversation(number)
    raise ValidationError unless number.is_a?(Integer) && number.positive?

    @repo.check_actor!(@account.id, @user.id)
    ticket = @account.conversations.find_by(display_id: number)
    context = { account: @account, user: @user, account_user: @account.account_users.find_by(user_id: @user.id) }
    raise NotFoundError unless ticket && ConversationPolicy.new(context, ticket).show?

    ticket
  end

  def present(row)
    event = { specversion: '1.0', type: EVENT, source: "/accounts/#{@account.id}/bundles", id: "#{row[:id]}:#{row[:version]}" }
    row.slice(:id, :version).merge(row[:payload].except('owner', 'request_digest', 'receipts')).merge(event: event)
  end

  def redact(value)
    value.gsub(/[^\s@]+@[^\s@]+/, '[email]').gsub(/\+?\d[\d .()-]{6,}\d/, '[phone]').truncate(2048)
  end

  def normalize(input)
    locale = input['locale']
    days = { 'EU' => 30, 'IN' => 60, 'US' => 90 }[input['region']]
    raise ValidationError unless days && %w[en-US ar he hi-IN bn-IN fr-FR].include?(locale)
    raise ValidationError unless [true, false].include?(input['consent'])

    labels = input['messages']
    validate_labels(labels)
    input.merge('direction' => %w[ar he].include?(locale) ? 'rtl' : 'ltr', 'retention_days' => days)
  end

  def validate_labels(labels)
    raise ValidationError unless labels.is_a?(Hash) && labels.keys.sort == %w[subject thread]
    raise ValidationError unless labels.values.all? { |text| text.is_a?(String) && text.match?(/\A[^{}<>\n]{1,128}\z/) }
    raise ValidationError unless Zlib.gzip(JSON.generate(labels)).bytesize < 15.kilobytes
  end
end
