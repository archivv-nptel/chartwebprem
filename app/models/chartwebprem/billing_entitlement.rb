# frozen_string_literal: true

module Chartwebprem
  class BillingEntitlement < ApplicationRecord
    self.table_name = 'chartwebprem_billing_entitlements'

    validates :tenant_id, :plan_tier, :status, presence: true
    validates :monthly_quota, numericality: { only_integer: true, greater_than: 0 }
  end
end
