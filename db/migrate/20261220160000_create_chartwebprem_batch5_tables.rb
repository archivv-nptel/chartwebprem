# frozen_string_literal: true

class CreateChartwebpremBatch5Tables < ActiveRecord::Migration[7.0]
  def change
    create_perf_benchmark_runs
    create_experiment_assignments
  end

  private

  def create_perf_benchmark_runs
    create_table :chartwebprem_perf_benchmark_runs, id: :uuid, if_not_exists: true do |t|
      t.integer :tenant_id, null: false
      t.string :route_key, null: false
      t.float :baseline_p95_ms, null: false
      t.float :optimized_p95_ms, null: false
      t.float :reduction_pct, null: false
      t.boolean :sla_met, null: false, default: false
      t.timestamps
    end

    add_foreign_key :chartwebprem_perf_benchmark_runs, :accounts, column: :tenant_id, on_delete: :cascade, if_not_exists: true
    add_index :chartwebprem_perf_benchmark_runs,
              %i[tenant_id route_key],
              name: 'idx_cw_perf_bench_tenant_route',
              if_not_exists: true
  end

  def create_experiment_assignments
    create_table :chartwebprem_experiment_assignments, id: :uuid, if_not_exists: true do |t|
      t.integer :tenant_id, null: false
      t.string :flag_key, null: false
      t.integer :rollout_pct, null: false, default: 0
      t.boolean :kill_switch, null: false, default: false
      t.string :default_variant, null: false, default: 'control'
      t.timestamps
    end

    add_foreign_key :chartwebprem_experiment_assignments, :accounts, column: :tenant_id, on_delete: :cascade, if_not_exists: true
    add_index :chartwebprem_experiment_assignments,
              %i[tenant_id flag_key],
              unique: true,
              name: 'idx_cw_exp_assign_tenant_flag',
              if_not_exists: true
  end
end
