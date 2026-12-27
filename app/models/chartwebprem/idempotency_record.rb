# frozen_string_literal: true

class Chartwebprem::IdempotencyRecord < ApplicationRecord
  self.table_name = 'chartwebprem_idempotency_records'

  validates :tenant_id, :feature_id, :idempotency_key, :state_id, :request_digest, presence: true
end
