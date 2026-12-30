class CreateChartwebpremSdkCredentials < ActiveRecord::Migration[7.1]
  def change
    create_table :chartwebprem_sdk_credentials, id: :uuid do |t|
      t.integer :tenant_id, null: false
      t.uuid :state_id, null: false
      t.string :token_sha256, limit: 64, null: false
      t.datetime :expires_at, null: false
      t.timestamps
      t.index :state_id, unique: true
      t.index :token_sha256, unique: true
      t.index %i[tenant_id expires_at]
      t.check_constraint "token_sha256 ~ '^[a-f0-9]{64}$'", name: 'cw_sdk_digest_format'
    end

    add_foreign_key :chartwebprem_sdk_credentials, :accounts, column: :tenant_id, on_delete: :cascade
    add_foreign_key :chartwebprem_sdk_credentials, :chartwebprem_feature_states, column: :state_id, on_delete: :cascade
  end
end
