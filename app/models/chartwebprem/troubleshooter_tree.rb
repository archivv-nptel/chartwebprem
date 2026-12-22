# frozen_string_literal: true

module Chartwebprem
  class TroubleshooterTree < ApplicationRecord
    self.table_name = 'chartwebprem_troubleshooter_trees'

    validates :tenant_id, :tree_name, presence: true
  end
end
