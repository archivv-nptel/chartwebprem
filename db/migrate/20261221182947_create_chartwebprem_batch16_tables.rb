# frozen_string_literal: true

class CreateChartwebpremBatch16Tables < ActiveRecord::Migration[7.0]
  def change
    create_sovereign_residencies
    create_autonomous_executions
  end

  private

  def create_sovereign_residencies
    create_table :chartwebprem_sovereign_residencies, id: :uuid, if_not_exists: true do |t|
      t.integer :tenant_id, null: false
      t.string :data_residency_region, null: false
      t.boolean :air_gapped, null: false, default: false
      t.boolean :cross_border_egress_allowed, null: false, default: false
      t.timestamps
    end

    add_foreign_key :chartwebprem_sovereign_residencies, :accounts, column: :tenant_id, on_delete: :cascade, if_not_exists: true
    add_index :chartwebprem_sovereign_residencies,
              %i[tenant_id data_residency_region],
              name: 'idx_cw_sovereign_tenant_region',
              if_not_exists: true
  end

  def create_autonomous_executions
    create_table :chartwebprem_autonomous_executions, id: :uuid, if_not_exists: true do |t|
      t.integer :tenant_id, null: false
      t.string :mcp_tool, null: false
      t.boolean :pii_redact_before_llm, null: false, default: true
      t.boolean :cite_kb_required, null: false, default: true
      t.timestamps
    end

    add_foreign_key :chartwebprem_autonomous_executions, :accounts, column: :tenant_id, on_delete: :cascade, if_not_exists: true
    add_index :chartwebprem_autonomous_executions,
              %i[tenant_id mcp_tool],
              name: 'idx_cw_autonomous_tenant_tool',
              if_not_exists: true
  end
end
