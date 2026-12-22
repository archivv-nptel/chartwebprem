# frozen_string_literal: true

module Chartwebprem
  class EnterpriseScimSync < ApplicationRecord
    self.table_name = 'chartwebprem_enterprise_scim_sync'

    validates :tenant_id, :provider, :audit_head_hash, presence: true
    validates :tuple_count, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  end
end
