# frozen_string_literal: true

class CreateChartwebpremBatch12Tables < ActiveRecord::Migration[7.0]
  def change
    create_social_escalations
    create_outage_banners
  end

  private

  def create_social_escalations
    create_table :chartwebprem_social_escalations, id: :uuid, if_not_exists: true do |t|
      t.integer :tenant_id, null: false
      t.string :platform, null: false
      t.string :social_handle, null: false
      t.string :intent_class, null: false
      t.string :thread_lock_owner, null: false
      t.timestamps
    end

    add_foreign_key :chartwebprem_social_escalations, :accounts, column: :tenant_id, on_delete: :cascade, if_not_exists: true
    add_index :chartwebprem_social_escalations,
              %i[tenant_id platform social_handle],
              name: 'idx_cw_social_esc_tenant_handle',
              if_not_exists: true
  end

  def create_outage_banners
    create_table :chartwebprem_outage_banners, id: :uuid, if_not_exists: true do |t|
      t.integer :tenant_id, null: false
      t.string :incident_key, null: false
      t.string :org_scope, null: false
      t.boolean :admin_confirmed, null: false, default: false
      t.integer :deflected_ticket_count, null: false, default: 0
      t.timestamps
    end

    add_foreign_key :chartwebprem_outage_banners, :accounts, column: :tenant_id, on_delete: :cascade, if_not_exists: true
    add_index :chartwebprem_outage_banners,
              %i[tenant_id incident_key],
              name: 'idx_cw_outage_banner_tenant_inc',
              if_not_exists: true
  end
end
