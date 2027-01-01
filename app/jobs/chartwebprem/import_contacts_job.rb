class Chartwebprem::ImportContactsJob < ApplicationJob
  queue_as :low

  retry_on ActiveRecord::Deadlocked, Redis::BaseError, RedisClient::Error, wait: :polynomially_longer, attempts: 4
  discard_on Chartwebprem::RuntimePrimitives::NotFoundError, Pundit::NotAuthorizedError, ActiveRecord::RecordNotFound

  def perform(account_id, actor_id, id, version)
    account = Account.active.find(account_id)
    user = account.account_users.administrator.find_by!(user_id: actor_id).user
    service = Chartwebprem::CompositionRoot.build_onboarding(account: account, user: user)
    result = service.process_chunk(id, version)
    return unless result&.dig(:record, :payload, 'stage') == 'running'

    self.class.perform_later(account_id, actor_id, id, result.dig(:record, :version))
  end
end
