class Chartwebprem::SlaPause < ApplicationRecord
  self.table_name = 'chartwebprem_sla_pauses'

  belongs_to :clock, class_name: 'Chartwebprem::SlaClock'
  validates :reason, inclusion: { in: %w[snoozed resolved] }
end
