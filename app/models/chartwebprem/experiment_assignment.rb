# frozen_string_literal: true

module Chartwebprem
  class ExperimentAssignment < ApplicationRecord
    self.table_name = 'chartwebprem_experiment_assignments'

    validates :tenant_id, :flag_key, :default_variant, presence: true
    validates :rollout_pct, numericality: { only_integer: true, greater_than_or_equal_to: 0, less_than_or_equal_to: 100 }
  end
end
