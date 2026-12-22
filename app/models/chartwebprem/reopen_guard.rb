# frozen_string_literal: true

module Chartwebprem
  class ReopenGuard < ApplicationRecord
    self.table_name = 'chartwebprem_reopen_guards'

    validates :tenant_id, :ticket_id, :guard_state, presence: true
  end
end
