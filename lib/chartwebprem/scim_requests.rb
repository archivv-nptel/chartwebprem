# frozen_string_literal: true

class Chartwebprem::ScimRequests
  include Chartwebprem::RuntimePrimitives

  FEATURE = 'R21-F27.requests'

  def initialize(account, user)
    @account = account
    @user = user
    @scope = { tenant_id: account.id, feature_id: FEATURE }
    @repo = repository(FEATURE)
  end

  def enqueue(input, key)
    row = @account.with_lock do
      actor = @account.account_users.administrator.lock.find_by!(user_id: @user.id)
      digest = Chartwebprem::RuntimePrimitives.sha256_hex([actor.id, input])
      prior = @repo.replay_for(key, digest)
      next prior if prior

      yield
      data = input.merge('status' => 'queued', 'operator_membership' => actor.id, 'request_digest' => digest)
      @repo.create_state(**@scope, actor_id: @user.id, entity_key: "scim-request:#{input.fetch('binding_id')}", payload: data, idempotency_key: key)
    end
    Chartwebprem::ScimGroupsJob.perform_later(@account.id, row[:id]) if row.dig(:payload, 'status') == 'queued'
    row.slice(:id, :replayed).merge(status: row.dig(:payload, 'status'))
  end

  def perform(id)
    @account.with_lock do
      row = @repo.find_state(**@scope, id: id)
      data = row.fetch(:payload)
      next unless data.fetch('status') == 'queued'

      @account.account_users.administrator.lock.find_by!(id: data.fetch('operator_membership'), user_id: @user.id)
      status = apply(data)
      @repo.update_state(**@scope, id: id, expected_version: row[:version], payload: data.merge('status' => status))
    end
  end

  private

  def apply(data)
    store = repository(Chartwebprem::Batch6::F27SsoScim::FEATURE_ID)
    service = Chartwebprem::CompositionRoot.build_sso_scim(account: @account, user: @user, repo: store)
    Account.transaction(requires_new: true) do
      service.change(data.fetch('binding_id'), data.fetch('expected_version'), groups: data.fetch('groups'))
    end
    'applied'
  rescue NotFoundError, ConflictError
    'stale'
  end

  def repository(feature)
    Chartwebprem::Persistence::DomainRepository.new(account: @account, user: @user, feature: feature,
                                                    signing_secret: Chartwebprem::CompositionRoot.signing_secret!)
  end
end
