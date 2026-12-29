# frozen_string_literal: true

class Chartwebprem::OutageBanner < ApplicationRecord
  self.table_name = 'chartwebprem_outage_banners'

  validates :tenant_id, :incident_key, :org_scope, presence: true
end
