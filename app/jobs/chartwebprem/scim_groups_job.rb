# frozen_string_literal: true

class Chartwebprem::ScimGroupsJob < ApplicationJob
  queue_as :low
  retry_on Chartwebprem::RuntimePrimitives::CircuitOpenError, wait: :polynomially_longer, attempts: 4, jitter: 0.15
  discard_on ActiveRecord::RecordNotFound, Pundit::NotAuthorizedError

  def perform(tenant, id)
    account = Account.active.find(tenant)
    request = Chartwebprem::StateRecord.find_by!(tenant_id: tenant, feature_id: "operations.#{Chartwebprem::ScimRequests::FEATURE}", id: id)
    user = account.account_users.administrator.find_by!(user_id: request.created_by).user
    Chartwebprem::ScimRequests.new(account, user).perform(id)
  end
end
