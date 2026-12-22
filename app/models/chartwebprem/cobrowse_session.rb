# frozen_string_literal: true

module Chartwebprem
  class CobrowseSession < ApplicationRecord
    self.table_name = 'chartwebprem_cobrowse_sessions'

    validates :tenant_id, :conversation_id, :r07_replay_url, presence: true
  end
end
