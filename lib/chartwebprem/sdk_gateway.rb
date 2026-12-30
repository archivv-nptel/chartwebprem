class Chartwebprem::SdkGateway
  include Chartwebprem::RuntimePrimitives

  SCHEMA = JSON.parse(Rails.root.join('sdk/v1/openapi.json').read).freeze
  METHODS = SCHEMA.fetch('paths').to_h do |path, data|
    operation = data.fetch('post')
    name = operation.dig('requestBody', 'content', 'application/json', 'schema', '$ref').split('/').last
    [path.split('/').last, [operation.fetch('x-scope'), JSONSchemer.schema(SCHEMA.dig('components', 'schemas', name))]]
  end.freeze

  def call(name, header, params)
    scope, validator = METHODS.fetch(name) { raise ValidationError }
    raise ValidationError unless params.is_a?(Hash) && params.values.none?(Float) && validator.valid?(params)

    @account = Account.active.find_by(id: params.fetch('account_id'))
    raise AuthorizationError unless @account

    @auth = Chartwebprem::SdkAuthorization.new(header, @account.id)
    @grant = @auth.verify(scope)
    limit!
    dispatch(name, params)
  end

  private

  def limit!
    raise RateLimitError unless Chartwebprem::RuntimePrimitives::TenantRateLimiter.new.allow?("sdk:#{@account.id}")
    raise CircuitOpenError if Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new.degraded?(@account.id)
  end

  def dispatch(name, data)
    case name
    when 'inspect_grant' then @grant.payload.slice('name', 'scopes', 'expires_at')
    when 'list_campaigns' then page(@account.campaigns, data, :title, :campaign_status)
    when 'list_conversations' then page(@account.conversations, data, :uuid, :status)
    when 'change_status' then change_status(data)
    else raise ValidationError
    end
  end

  def page(relation, data, title, status)
    size = data.fetch('limit')
    records = relation.where('display_id > ?', data.fetch('after_id')).order(:display_id).limit(size + 1).pluck(:display_id, title, status)
    items = records.first(size).map { |id, label, value| { id: id, label: label.to_s, status: value.to_s } }
    { items: items, next_after_id: records.size > size ? items.last.fetch(:id) : 0 }
  end

  def change_status(data)
    @account.with_lock do
      raise ForbiddenError unless @account.active?

      @grant = @auth.verify('write:conversations')
      repo = write_repository
      key = Digest::SHA256.hexdigest([@grant.id, data.fetch('request_key')].to_json)
      digest = Digest::SHA256.hexdigest(data.sort.to_h.to_json)
      prior = repo.replay_for(key, digest)
      next prior[:payload].fetch('result') if prior

      persist(repo, key, digest, data)
    end
  end

  def write_repository
    user = User.find(@grant.created_by)
    Chartwebprem::Persistence::DomainRepository.new(account: @account, user: user, feature: 'R21-F16.changes',
                                                    signing_secret: Chartwebprem::CompositionRoot.signing_secret!)
  end

  def persist(repo, key, digest, data)
    ticket = @account.conversations.lock.find_by!(display_id: data.fetch('id'))
    raise ConflictError unless ticket.status == data.fetch('expected_status')

    ticket.update!(status: data.fetch('status'))
    result = { 'id' => ticket.display_id, 'status' => ticket.status }
    repo.create_state(tenant_id: @account.id, actor_id: @grant.created_by, feature_id: 'R21-F16.changes', entity_key: "ticket-#{ticket.id}",
                      payload: { 'request_digest' => digest, 'result' => result, 'grant_id' => @grant.id }, idempotency_key: key)
    result
  end
end
