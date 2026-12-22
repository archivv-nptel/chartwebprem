# frozen_string_literal: true

module Chartwebprem
  class McpActionProcedure < ApplicationRecord
    self.table_name = 'chartwebprem_mcp_action_procedures'

    validates :tenant_id, :procedure_name, :fsm_state, :procedure_sha256, presence: true
    validates :amount_cents, :spend_cap_cents, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  end
end
