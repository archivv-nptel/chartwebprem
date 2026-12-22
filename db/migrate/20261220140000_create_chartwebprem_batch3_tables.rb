# frozen_string_literal: true

class CreateChartwebpremBatch3Tables < ActiveRecord::Migration[7.0]
  def change
    create_table :chartwebprem_telemetry_slo_windows, id: :uuid, if_not_exists: true do |t|
      t.string :tenant_id, null: false
      t.string :service_name, null: false
      t.float :target_availability, null: false, default: 0.999
      t.float :observed_error_rate, null: false, default: 0.0
      t.float :burn_rate, null: false, default: 0.0
      t.integer :sampled_traces_count, null: false, default: 0
      t.string :window_sha256, null: false
      t.timestamps
    end

    add_index :chartwebprem_telemetry_slo_windows,
              %i[tenant_id service_name created_at],
              name: 'idx_cw_telemetry_slo_tenant_service',
              if_not_exists: true

    create_table :chartwebprem_search_sync_checkpoints, id: :uuid, if_not_exists: true do |t|
      t.string :tenant_id, null: false
      t.string :index_name, null: false
      t.integer :document_count, null: false, default: 0
      t.string :corpus_sha256, null: false
      t.string :status, null: false, default: 'synced'
      t.timestamps
    end

    add_index :chartwebprem_search_sync_checkpoints,
              %i[tenant_id index_name],
              unique: true,
              name: 'idx_cw_search_ckpt_tenant_index',
              if_not_exists: true
  end
end
