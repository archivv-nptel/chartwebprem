# frozen_string_literal: true

module Chartwebprem
  class IdempotencyRecord < ApplicationRecord
    self.table_name = 'chartwebprem_idempotency_records'

    validates :tenant_id, :feature_id, :idempotency_key, :response_json, presence: true
  end
end
