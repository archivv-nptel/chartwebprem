# frozen_string_literal: true

class CreateChartwebpremBatch15Tables < ActiveRecord::Migration[7.0]
  def change
    create_pii_vault_records
    create_rebac_policies
  end

  private

  def create_pii_vault_records
    create_table :chartwebprem_pii_vault_records, id: :uuid, if_not_exists: true do |t|
      t.integer :tenant_id, null: false
      t.string :conversation_ref, null: false
      t.boolean :hipaa_vault_enabled, null: false, default: true
      t.integer :redactions_count, null: false, default: 0
      t.timestamps
    end

    add_foreign_key :chartwebprem_pii_vault_records, :accounts, column: :tenant_id, on_delete: :cascade, if_not_exists: true
    add_index :chartwebprem_pii_vault_records,
              %i[tenant_id conversation_ref],
              name: 'idx_cw_pii_vault_tenant_conv',
              if_not_exists: true
  end

  def create_rebac_policies
    create_table :chartwebprem_rebac_policies, id: :uuid, if_not_exists: true do |t|
      t.integer :tenant_id, null: false
      t.string :role_name, null: false
      t.string :role_template, null: false
      t.string :audit_sha256, null: false
      t.timestamps
    end

    add_foreign_key :chartwebprem_rebac_policies, :accounts, column: :tenant_id, on_delete: :cascade, if_not_exists: true
    add_index :chartwebprem_rebac_policies,
              %i[tenant_id role_name],
              name: 'idx_cw_rebac_tenant_role',
              if_not_exists: true
  end
end
