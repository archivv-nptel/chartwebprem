# frozen_string_literal: true

class CreateChartwebpremBatch4Tables < ActiveRecord::Migration[7.0]
  def change
    create_storage_partition_catalog
    create_billing_entitlements
  end

  private

  def create_storage_partition_catalog
    create_table :chartwebprem_storage_partition_catalog, id: :uuid, if_not_exists: true do |t|
      t.integer :tenant_id, null: false
      t.string :table_name_key, null: false
      t.integer :shard_id, null: false
      t.integer :shard_count, null: false
      t.string :range_granularity, null: false, default: 'monthly'
      t.string :ddl_sha256, null: false
      t.timestamps
    end

    add_foreign_key :chartwebprem_storage_partition_catalog, :accounts, column: :tenant_id, on_delete: :cascade, if_not_exists: true
    add_index :chartwebprem_storage_partition_catalog,
              %i[tenant_id table_name_key],
              unique: true,
              name: 'idx_cw_storage_part_tenant_table',
              if_not_exists: true
  end

  def create_billing_entitlements
    create_table :chartwebprem_billing_entitlements, id: :uuid, if_not_exists: true do |t|
      t.integer :tenant_id, null: false
      t.string :plan_tier, null: false
      t.integer :monthly_quota, null: false
      t.integer :overage_rate_cents_per_1k, null: false, default: 250
      t.string :status, null: false, default: 'active'
      t.timestamps
    end

    add_foreign_key :chartwebprem_billing_entitlements, :accounts, column: :tenant_id, on_delete: :cascade, if_not_exists: true
    add_index :chartwebprem_billing_entitlements,
              %i[tenant_id plan_tier],
              name: 'idx_cw_billing_entitlements_tenant_plan',
              if_not_exists: true
  end
end
