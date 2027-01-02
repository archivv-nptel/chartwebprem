class EnforceConversationLeaseIdentity < ActiveRecord::Migration[8.0]
  def change
    add_index :chartwebprem_collision_locks, %i[tenant_id ticket_id], unique: true, name: :unique_reply_lease, if_not_exists: true
    create_table :chartwebprem_draft_revisions, if_not_exists: true do |t|
      t.integer :tenant_id, null: false
      t.integer :conversation_id, null: false
      t.integer :actor_id, null: false
      t.string :digest, limit: 64, null: false
      t.timestamps
      t.index %i[tenant_id conversation_id id], name: :index_draft_revisions_for_conversation
    end
    add_foreign_key :chartwebprem_draft_revisions, :accounts, column: :tenant_id, on_delete: :cascade, if_not_exists: true
    add_foreign_key :chartwebprem_draft_revisions, :conversations, on_delete: :cascade, if_not_exists: true
  end
end
