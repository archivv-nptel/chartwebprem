class CreateReplySendReceipts < ActiveRecord::Migration[8.0]
  def change
    create_table :chartwebprem_reply_send_receipts, if_not_exists: true do |t|
      t.integer :account_id, null: false
      t.integer :conversation_id, null: false
      t.integer :user_id, null: false
      t.integer :message_id, null: false
      t.string :request_key, limit: 128, null: false
      t.string :payload_sha256, limit: 64, null: false
      t.timestamps
      t.index %i[account_id conversation_id user_id request_key], name: :unique_chartwebprem_send_request, unique: true
      t.index :message_id, unique: true
      t.index :conversation_id
      t.index :user_id
    end
    %i[accounts conversations users messages].each do |parent|
      add_foreign_key :chartwebprem_reply_send_receipts, parent, on_delete: :cascade, if_not_exists: true
    end
  end
end
