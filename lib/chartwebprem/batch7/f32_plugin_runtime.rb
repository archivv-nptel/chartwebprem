# frozen_string_literal: true

class Chartwebprem::Batch7::F32PluginRuntime
  include Chartwebprem::RuntimePrimitives

  FEATURE_ID = 'R21-F32'
  EVENT = 'com.meridian.r21.sandboxed_plugin_marketplace_hook_runtime.v1'
  ENTITY = 'chartwebprem_installed_extensions_f32'

  SCOPES = %w[read_tickets read_priority].freeze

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
    raise ValidationError unless [true, false].include?(input.fetch('enabled'))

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

  def read(id, version, data)
    @account.with_lock do
      grant = owned(id, version)[:payload]
      authorize_grant!(grant)
      raise CircuitOpenError if TenantDegradedRegistry.new.degraded?(@account.id)

      ticket = conversation(data['conversation_id'])
      fields = %i[display_id status]
      fields << :priority if grant['capabilities'].include?('read_priority')
      { contract: 'internal.core.v1', capability: 'read_tickets', conversation: ticket.slice(*fields), manifest: grant['manifest'] }
    end
  end

  private

  def ensure_unique!(data)
    filter = data.slice('owner', 'slug')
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
    event = { specversion: '1.0', type: EVENT, source: "/accounts/#{@account.id}/extensions", id: "#{row[:id]}:#{row[:version]}" }
    row.slice(:id, :version).merge(row[:payload].except('owner', 'request_digest', 'receipts')).merge(event: event)
  end

  def trusted?(origin)
    return false unless origin.is_a?(String) && origin.match?(%r{\Ahttps://[a-z0-9.-]{1,200}\z})

    ENV.fetch('CHARTWEBPREM_PLUGIN_ORIGINS', '').split(',').include?(origin)
  end

  def authorize_grant!(grant)
    raise NotFoundError unless grant['enabled'] && trusted?(grant['origin'])
    raise NotFoundError unless grant.fetch('capabilities', []).include?('read_tickets')
    raise NotFoundError unless grant['manifest'] == manifest(grant)
  end

  def manifest(input)
    Digest::SHA256.hexdigest(JSON.generate(input.values_at('slug', 'origin', 'capabilities')))
  end

  def scopes(input)
    requested = input.fetch('capabilities', ['read_tickets'])
    raise ValidationError unless requested.is_a?(Array) && requested.length.between?(1, SCOPES.size)
    raise ValidationError unless requested.include?('read_tickets') && requested.uniq == requested && (requested - SCOPES).empty?

    requested.sort
  end

  def normalize(input)
    slug = input.fetch('slug')
    raise ValidationError unless slug.is_a?(String) && slug.match?(/\A[a-z][a-z0-9-]{1,48}\z/)
    raise ValidationError unless trusted?(input.fetch('origin'))

    grant = input.merge('capabilities' => scopes(input), 'enabled' => true)
    grant.merge('manifest' => manifest(grant))
  end
end
