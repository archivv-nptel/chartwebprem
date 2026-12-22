# frozen_string_literal: true

module Chartwebprem
  class RebacPolicy < ApplicationRecord
    self.table_name = 'chartwebprem_rebac_policies'

    validates :tenant_id, :role_name, :role_template, :audit_sha256, presence: true
  end
end
