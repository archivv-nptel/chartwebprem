# frozen_string_literal: true

module Chartwebprem
  class AutonomousExecution < ApplicationRecord
    self.table_name = 'chartwebprem_autonomous_executions'

    validates :tenant_id, :mcp_tool, presence: true
  end
end
