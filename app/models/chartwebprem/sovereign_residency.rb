# frozen_string_literal: true

class Chartwebprem::SovereignResidency < ApplicationRecord
  self.table_name = 'chartwebprem_sovereign_residencies'

  validates :tenant_id, :data_residency_region, presence: true
end
