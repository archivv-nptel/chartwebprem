# frozen_string_literal: true

class CreateChartwebpremBatch9Tables < ActiveRecord::Migration[7.0]
  def change
    create_table :chartwebprem_mcp_action_procedures, id: :uuid, if_not_exists: true do |t|
      t.string :tenant_id, null: false
      t.string :procedure_name, null: false
      t.integer :amount_cents, null: false, default: 0
      t.integer :spend_cap_cents, null: false, default: 5000
      t.string :fsm_state, null: false
      t.string :procedure_sha256, null: false
      t.timestamps
    end

    add_index :chartwebprem_mcp_action_procedures,
              %i[tenant_id procedure_name],
              name: 'idx_cw_mcp_proc_tenant_name',
              if_not_exists: true

    create_table :chartwebprem_citation_guarded_replies, id: :uuid, if_not_exists: true do |t|
      t.string :tenant_id, null: false
      t.string :guard_status, null: false
      t.decimal :faithfulness_score, precision: 5, scale: 4, null: false
      t.string :audit_sha256, null: false
      t.timestamps
    end

    add_index :chartwebprem_citation_guarded_replies,
              %i[tenant_id guard_status],
              name: 'idx_cw_citation_tenant_status',
              if_not_exists: true
  end
end
