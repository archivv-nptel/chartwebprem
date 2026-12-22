# frozen_string_literal: true

module Chartwebprem
  class AiRoutingTrace < ApplicationRecord
    self.table_name = 'chartwebprem_ai_routing_traces'

    validates :tenant_id, :policy_id, :selected_model, :trace_sha256, presence: true
    validates :dlp_redactions_count, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  end
end
