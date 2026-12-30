class CreateChartwebpremOperationReceipts < ActiveRecord::Migration[7.1]
  def change
    create_table :chartwebprem_operation_receipts, id: :uuid, if_not_exists: true do |t|
      t.references :account, type: :integer, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :conversation, type: :integer, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :account_user, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.string :feature_id, null: false, limit: 7
      t.uuid :configuration_id, null: false
      t.integer :configuration_version, null: false
      t.string :request_key, null: false, limit: 128
      t.string :effect_key, limit: 64
      t.jsonb :result, null: false
      t.timestamps
      t.index [:account_id, :feature_id, :request_key], unique: true, name: 'idx_cwp_operation_retry'
      t.index [:account_id, :feature_id, :effect_key], unique: true, name: 'idx_cwp_operation_effect'
      t.index [:conversation_id, :feature_id, :created_at], name: 'idx_cwp_ticket_history'
      t.index :account_user_id, name: 'idx_cwp_operation_actor'
    end
  end
end
