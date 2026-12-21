# frozen_string_literal: true

class CreateChartwebpremBatch2Tables < ActiveRecord::Migration[7.0]
  def change
    create_outbox_events
    create_ai_routing_traces
  end

  private

  def create_outbox_events
    create_table :chartwebprem_outbox_events, id: :uuid, if_not_exists: true do |t|
      t.integer :tenant_id, null: false
      t.string :feature_id, null: false
      t.string :event_type, null: false
      t.string :status, null: false, default: 'pending'
      t.integer :attempts, null: false, default: 0
      t.string :payload_sha256, null: false
      t.jsonb :payload, null: false, default: {}
      t.timestamps
    end

    add_foreign_key :chartwebprem_outbox_events, :accounts, column: :tenant_id, on_delete: :cascade, if_not_exists: true
    add_index :chartwebprem_outbox_events,
              %i[tenant_id feature_id status],
              name: 'idx_cw_outbox_tenant_feature_status',
              if_not_exists: true
  end

  def create_ai_routing_traces
    create_table :chartwebprem_ai_routing_traces, id: :uuid, if_not_exists: true do |t|
      t.integer :tenant_id, null: false
      t.string :policy_id, null: false
      t.string :selected_model, null: false
      t.float :cost_per_1k, null: false
      t.float :router_overhead_ms, null: false
      t.integer :dlp_redactions_count, null: false, default: 0
      t.boolean :degraded_fallback, null: false, default: false
      t.string :trace_sha256, null: false
      t.timestamps
    end

    add_foreign_key :chartwebprem_ai_routing_traces, :accounts, column: :tenant_id, on_delete: :cascade, if_not_exists: true
    add_index :chartwebprem_ai_routing_traces,
              %i[tenant_id policy_id created_at],
              name: 'idx_cw_ai_traces_tenant_policy',
              if_not_exists: true
  end
end
