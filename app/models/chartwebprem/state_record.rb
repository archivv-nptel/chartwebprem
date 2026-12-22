# frozen_string_literal: true

module Chartwebprem
  class StateRecord < ApplicationRecord
    self.table_name = 'chartwebprem_feature_states'

    validates :tenant_id, :feature_id, :entity_key, :status, :created_by, presence: true
    validates :version, numericality: { only_integer: true, greater_than: 0 }
  end
end
