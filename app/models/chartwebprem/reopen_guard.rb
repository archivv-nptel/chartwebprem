# frozen_string_literal: true

class Chartwebprem::ReopenGuard < ApplicationRecord
  self.table_name = 'chartwebprem_reopen_guards'

  validates :tenant_id, :ticket_id, :guard_state, presence: true
end
