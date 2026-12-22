# frozen_string_literal: true

module Chartwebprem
  class RevenueSlaPolicy < ApplicationRecord
    self.table_name = 'chartwebprem_revenue_sla_policies'

    validates :tenant_id, :account_external_id, :arr_tier, presence: true
  end
end
