# frozen_string_literal: true

class CreateChartwebpremBatch7Tables < ActiveRecord::Migration[7.0]
  def change
    create_deployment_release_meta
    create_installed_extensions
  end

  private

  def create_deployment_release_meta
    create_table :chartwebprem_deployment_release_meta, id: :uuid, if_not_exists: true do |t|
      t.integer :tenant_id, null: false
      t.string :release_version, null: false
      t.string :bundle_sha256, null: false
      t.integer :boot_time_sec, null: false, default: 0
      t.boolean :air_gapped, null: false, default: true
      t.timestamps
    end

    add_foreign_key :chartwebprem_deployment_release_meta, :accounts, column: :tenant_id, on_delete: :cascade, if_not_exists: true
    add_index :chartwebprem_deployment_release_meta,
              %i[tenant_id release_version],
              name: 'idx_cw_deploy_meta_tenant_version',
              if_not_exists: true
  end

  def create_installed_extensions
    create_table :chartwebprem_installed_extensions, id: :uuid, if_not_exists: true do |t|
      t.integer :tenant_id, null: false
      t.string :plugin_slug, null: false
      t.string :manifest_sha256, null: false
      t.string :status, null: false, default: 'active'
      t.timestamps
    end

    add_foreign_key :chartwebprem_installed_extensions, :accounts, column: :tenant_id, on_delete: :cascade, if_not_exists: true
    add_index :chartwebprem_installed_extensions,
              %i[tenant_id plugin_slug],
              unique: true,
              name: 'idx_cw_extensions_tenant_slug',
              if_not_exists: true
  end
end
