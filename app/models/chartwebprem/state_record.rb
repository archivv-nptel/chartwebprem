# frozen_string_literal: true

class Chartwebprem::StateRecord < ApplicationRecord
  self.table_name = 'chartwebprem_feature_states'

  after_update :invalidate_business_clocks, if: :saved_change_to_version?

  validates :tenant_id, :feature_id, :entity_key, :status, :created_by, presence: true
  validates :version, numericality: { only_integer: true, greater_than: 0 }

  private

  def invalidate_business_clocks
    Chartwebprem::SlaClock.calendar_changed!(self)
  end
end
