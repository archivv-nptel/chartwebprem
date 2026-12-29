# frozen_string_literal: true

class Chartwebprem::UsageLedger < ApplicationRecord
  self.table_name = 'chartwebprem_usage_ledgers'

  validates :tenant_id, :feature_id, :actor_id, :operation, presence: true
  validates :units, numericality: { only_integer: true, greater_than: 0 }
  after_create { Chartwebprem::TelemetryCapture.usage(self) }

  def readonly?
    persisted?
  end
end
