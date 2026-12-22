# frozen_string_literal: true

class CreateChartwebpremBatch6Tables < ActiveRecord::Migration[7.0]
  def change
    create_table :chartwebprem_comms_delivery_log, id: :uuid, if_not_exists: true do |t|
      t.string :tenant_id, null: false
      t.string :sender_domain, null: false
      t.string :recipient_hash, null: false
      t.string :mta_sts_mode, null: false, default: 'enforce'
      t.string :status, null: false, default: 'enqueued'
      t.timestamps
    end

    add_index :chartwebprem_comms_delivery_log,
              %i[tenant_id sender_domain],
              name: 'idx_cw_comms_delivery_tenant_domain',
              if_not_exists: true

    create_table :chartwebprem_enterprise_scim_sync, id: :uuid, if_not_exists: true do |t|
      t.string :tenant_id, null: false
      t.string :provider, null: false
      t.string :audit_head_hash, null: false
      t.integer :tuple_count, null: false, default: 0
      t.timestamps
    end

    add_index :chartwebprem_enterprise_scim_sync,
              %i[tenant_id provider],
              name: 'idx_cw_scim_sync_tenant_provider',
              if_not_exists: true
  end
end
