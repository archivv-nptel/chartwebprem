# frozen_string_literal: true

class CreateChartwebpremBatch13Tables < ActiveRecord::Migration[7.0]
  def change
    create_cobrowse_sessions
    create_qa_scorecards
  end

  private

  def create_cobrowse_sessions
    create_table :chartwebprem_cobrowse_sessions, id: :uuid, if_not_exists: true do |t|
      t.integer :tenant_id, null: false
      t.string :conversation_id, null: false
      t.string :r07_replay_url, null: false
      t.boolean :pii_mask_enforced, null: false, default: true
      t.timestamps
    end

    add_foreign_key :chartwebprem_cobrowse_sessions, :accounts, column: :tenant_id, on_delete: :cascade, if_not_exists: true
    add_index :chartwebprem_cobrowse_sessions,
              %i[tenant_id conversation_id],
              name: 'idx_cw_cobrowse_tenant_conv',
              if_not_exists: true
  end

  def create_qa_scorecards
    create_table :chartwebprem_qa_scorecards, id: :uuid, if_not_exists: true do |t|
      t.integer :tenant_id, null: false
      t.string :ticket_id, null: false
      t.string :agent_id, null: false
      t.decimal :overall_score, precision: 5, scale: 2, null: false
      t.boolean :human_calibration_required, null: false, default: false
      t.timestamps
    end

    add_foreign_key :chartwebprem_qa_scorecards, :accounts, column: :tenant_id, on_delete: :cascade, if_not_exists: true
    add_index :chartwebprem_qa_scorecards,
              %i[tenant_id agent_id],
              name: 'idx_cw_qa_scorecard_tenant_agent',
              if_not_exists: true
  end
end
