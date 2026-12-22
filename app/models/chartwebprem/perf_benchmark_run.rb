# frozen_string_literal: true

module Chartwebprem
  class PerfBenchmarkRun < ApplicationRecord
    self.table_name = 'chartwebprem_perf_benchmark_runs'

    validates :tenant_id, :route_key, presence: true
    validates :baseline_p95_ms, :optimized_p95_ms, numericality: { greater_than: 0 }
  end
end
