# frozen_string_literal: true

module Chartwebprem
  class StoragePartitionCatalog < ApplicationRecord
    self.table_name = 'chartwebprem_storage_partition_catalog'

    validates :tenant_id, :table_name_key, :range_granularity, :ddl_sha256, presence: true
    validates :shard_id, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
    validates :shard_count, numericality: { only_integer: true, greater_than: 0 }
  end
end
