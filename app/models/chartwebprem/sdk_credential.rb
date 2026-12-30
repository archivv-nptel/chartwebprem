class Chartwebprem::SdkCredential < ApplicationRecord
  self.table_name = 'chartwebprem_sdk_credentials'

  belongs_to :state, class_name: 'Chartwebprem::StateRecord'

  validate :grant_owner

  private

  def grant_owner
    return if state && state.tenant_id == tenant_id && state.feature_id == 'operations.R21-F16'

    errors.add(:state, :invalid)
  end
end
