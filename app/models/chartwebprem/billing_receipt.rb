class Chartwebprem::BillingReceipt < ApplicationRecord
  self.table_name = 'chartwebprem_billing_receipts'

  def readonly?
    persisted?
  end
end
