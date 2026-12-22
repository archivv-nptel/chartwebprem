# frozen_string_literal: true

module Chartwebprem
  class PromptExperiment < ApplicationRecord
    self.table_name = 'chartwebprem_prompt_experiments'

    validates :tenant_id, :experiment_key, :assigned_arm, presence: true
  end
end
