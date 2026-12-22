# frozen_string_literal: true

module Chartwebprem
  class SearchSyncCheckpoint < ApplicationRecord
    self.table_name = 'chartwebprem_search_sync_checkpoints'

    validates :tenant_id, :index_name, :corpus_sha256, :status, presence: true
    validates :document_count, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  end
end
