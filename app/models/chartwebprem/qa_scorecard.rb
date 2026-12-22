# frozen_string_literal: true

module Chartwebprem
  class QaScorecard < ApplicationRecord
    self.table_name = 'chartwebprem_qa_scorecards'

    validates :tenant_id, :ticket_id, :agent_id, presence: true
  end
end
