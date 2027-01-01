class CreateChartwebpremVaultIdentities < ActiveRecord::Migration[7.1]
  def change
    create_table :chartwebprem_vault_identities, id: :uuid, if_not_exists: true do |t|
      t.integer :tenant_id, null: false
      t.uuid :vault_id, null: false
      t.bigint :key_version, null: false
      t.timestamps
      t.check_constraint 'key_version > 0', name: 'cw_vault_epoch_positive'
      t.index %i[tenant_id vault_id], unique: true, name: 'cw_vault_identity'
    end
    add_foreign_key :chartwebprem_vault_identities, :accounts, column: :tenant_id, on_delete: :cascade, if_not_exists: true
  end
end
