class CreateChartwebpremBillingReceipts < ActiveRecord::Migration[7.1]
  def change
    create_table :chartwebprem_billing_receipts, if_not_exists: true do |t|
      t.integer :tenant_id, null: false
      t.string :provider_event, null: false
      t.string :customer, null: false
      t.string :kind, null: false
      t.string :resource, null: false
      t.datetime :occurred_at, null: false
      t.bigint :units, null: false, default: 0
      t.jsonb :details, null: false
      t.string :signature, null: false
      t.timestamps
      t.index :provider_event, unique: true, name: 'cw_bill_event_once'
      t.index %i[tenant_id customer kind occurred_at], name: 'cw_bill_window'
      t.index %i[tenant_id customer kind id], name: 'cw_bill_version'
      t.index %i[tenant_id customer kind resource occurred_at], name: 'cw_bill_object'
      t.check_constraint "kind IN ('subscription', 'invoice', 'credit', 'usage')", name: 'cw_bill_kind'
      t.check_constraint "(kind = 'usage' AND units > 0) OR (kind != 'usage' AND units = 0)", name: 'cw_bill_units'
    end
    add_foreign_key :chartwebprem_billing_receipts, :accounts, column: :tenant_id, on_delete: :cascade, if_not_exists: true
  end
end
