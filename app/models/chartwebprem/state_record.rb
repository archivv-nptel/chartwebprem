# frozen_string_literal: true

class Chartwebprem::StateRecord < ApplicationRecord
  after_destroy :queue_public_index_update
  after_save :queue_public_index_update

  self.table_name = 'chartwebprem_feature_states'

  validates :tenant_id, :feature_id, :entity_key, :status, :created_by, presence: true
  validates :version, numericality: { only_integer: true, greater_than: 0 }

  def queue_public_index_update
    Chartwebprem::PortalReindex.setting_changed(self)
  end
  private :queue_public_index_update
end
