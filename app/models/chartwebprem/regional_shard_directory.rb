# frozen_string_literal: true

module Chartwebprem
  class RegionalShardDirectory < ApplicationRecord
    self.table_name = 'chartwebprem_regional_shard_directory'

    validates :tenant_id, :home_region, presence: true
    validates :edge_ttfb_ms, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  end
end
