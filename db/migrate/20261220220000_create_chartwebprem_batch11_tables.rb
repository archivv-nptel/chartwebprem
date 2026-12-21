# frozen_string_literal: true

class CreateChartwebpremBatch11Tables < ActiveRecord::Migration[7.0]
  def change
    create_revenue_sla_policies
    create_whatsapp_windows
  end

  private

  def create_revenue_sla_policies
    create_table :chartwebprem_revenue_sla_policies, id: :uuid, if_not_exists: true do |t|
      t.integer :tenant_id, null: false
      t.string :account_external_id, null: false
      t.string :arr_tier, null: false
      t.integer :target_response_minutes, null: false
      t.integer :days_to_renewal, null: false
      t.timestamps
    end

    add_foreign_key :chartwebprem_revenue_sla_policies, :accounts, column: :tenant_id, on_delete: :cascade, if_not_exists: true
    add_index :chartwebprem_revenue_sla_policies,
              %i[tenant_id account_external_id],
              name: 'idx_cw_rev_sla_tenant_acct',
              if_not_exists: true
  end

  def create_whatsapp_windows
    create_table :chartwebprem_whatsapp_windows, id: :uuid, if_not_exists: true do |t|
      t.integer :tenant_id, null: false
      t.string :phone_e164, null: false
      t.string :window_status, null: false
      t.boolean :customer_opted_in, null: false, default: false
      t.decimal :estimated_cost_usd, precision: 8, scale: 4, null: false, default: 0
      t.timestamps
    end

    add_foreign_key :chartwebprem_whatsapp_windows, :accounts, column: :tenant_id, on_delete: :cascade, if_not_exists: true
    add_index :chartwebprem_whatsapp_windows,
              %i[tenant_id phone_e164],
              name: 'idx_cw_wa_window_tenant_phone',
              if_not_exists: true
  end
end
