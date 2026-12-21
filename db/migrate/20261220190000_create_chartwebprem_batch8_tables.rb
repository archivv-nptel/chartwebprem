# frozen_string_literal: true

class CreateChartwebpremBatch8Tables < ActiveRecord::Migration[7.0]
  def change
    create_regional_shard_directory
    create_ecosystem_federation_links
  end

  private

  def create_regional_shard_directory
    create_table :chartwebprem_regional_shard_directory, id: :uuid, if_not_exists: true do |t|
      t.integer :tenant_id, null: false
      t.string :home_region, null: false
      t.boolean :residency_locked, null: false, default: true
      t.integer :edge_ttfb_ms, null: false, default: 25
      t.timestamps
    end

    add_foreign_key :chartwebprem_regional_shard_directory, :accounts, column: :tenant_id, on_delete: :cascade, if_not_exists: true
    add_index :chartwebprem_regional_shard_directory,
              %i[tenant_id home_region],
              name: 'idx_cw_shard_dir_tenant_region',
              if_not_exists: true
  end

  def create_ecosystem_federation_links
    create_table :chartwebprem_ecosystem_federation_links, id: :uuid, if_not_exists: true do |t|
      t.integer :tenant_id, null: false
      t.string :peer_org_id, null: false
      t.string :attestation_hmac, null: false
      t.string :status, null: false, default: 'active'
      t.timestamps
    end

    add_foreign_key :chartwebprem_ecosystem_federation_links, :accounts, column: :tenant_id, on_delete: :cascade, if_not_exists: true
    add_index :chartwebprem_ecosystem_federation_links,
              %i[tenant_id peer_org_id],
              unique: true,
              name: 'idx_cw_fed_links_tenant_peer',
              if_not_exists: true
  end
end
