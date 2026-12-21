# frozen_string_literal: true

class Chartwebprem::QaScorecard < ApplicationRecord
  self.table_name = 'chartwebprem_qa_scorecards'

  validates :tenant_id, :ticket_id, :agent_id, presence: true
end
