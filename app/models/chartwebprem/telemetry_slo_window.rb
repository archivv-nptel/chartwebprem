# frozen_string_literal: true

module Chartwebprem
  class TelemetrySloWindow < ApplicationRecord
    self.table_name = 'chartwebprem_telemetry_slo_windows'

    validates :tenant_id, :service_name, :window_sha256, presence: true
    validates :sampled_traces_count, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  end
end
