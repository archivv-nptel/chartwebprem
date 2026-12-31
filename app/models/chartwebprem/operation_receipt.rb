class Chartwebprem::OperationReceipt < ApplicationRecord
  self.table_name = 'chartwebprem_operation_receipts'

  belongs_to :account
  belongs_to :account_user
  belongs_to :conversation
  validates :request_key, :configuration_id, :feature_id, :result, presence: true
  validate :consistent_tenant

  private

  def consistent_tenant
    return if account_id && account_user&.account_id == account_id && conversation&.account_id == account_id

    errors.add(:account, :invalid)
  end
end
