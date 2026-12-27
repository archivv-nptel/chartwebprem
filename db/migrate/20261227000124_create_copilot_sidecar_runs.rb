class CreateCopilotSidecarRuns < ActiveRecord::Migration[8.0]
  def change
    create_table :chartwebprem_core_f01_state_f01, if_not_exists: true do |t|
      t.bigint :tenant_id, null: false
      t.references :account_user, null: false
      t.references :conversation, null: false
      t.string :idempotency_key, null: false, limit: 128
      t.string :status, null: false
      t.jsonb :payload_json, null: false, default: {}
      t.jsonb :checkpoints, null: false, default: []
      t.string :audit_checksum, null: false, limit: 64
      t.timestamps

      t.index [:tenant_id, :idempotency_key], unique: true, name: 'uniq_copilot_sidecar_tenant_key'
      t.index [:status, :updated_at], name: 'index_copilot_sidecar_by_status_and_updated_at'
      t.index :created_at
    end
    add_foreign_key :chartwebprem_core_f01_state_f01, :accounts, column: :tenant_id, on_delete: :cascade, if_not_exists: true
    add_foreign_key :chartwebprem_core_f01_state_f01, :account_users, on_delete: :cascade, if_not_exists: true
    add_foreign_key :chartwebprem_core_f01_state_f01, :conversations, on_delete: :cascade, if_not_exists: true
  end
end
