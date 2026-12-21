# frozen_string_literal: true

class Chartwebprem::AutonomousExecution < ApplicationRecord
  self.table_name = 'chartwebprem_autonomous_executions'

  validates :tenant_id, :mcp_tool, presence: true
end
