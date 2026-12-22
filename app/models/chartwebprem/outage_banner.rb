# frozen_string_literal: true

module Chartwebprem
  class OutageBanner < ApplicationRecord
    self.table_name = 'chartwebprem_outage_banners'

    validates :tenant_id, :incident_key, :org_scope, presence: true
  end
end
