# frozen_string_literal: true

module Chartwebprem
  class OutboxEvent < ApplicationRecord
    self.table_name = 'chartwebprem_outbox_events'

    validates :tenant_id, :feature_id, :event_type, :status, :payload_sha256, presence: true
    validates :attempts, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  end
end
