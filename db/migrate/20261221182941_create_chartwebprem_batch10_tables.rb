# frozen_string_literal: true

class CreateChartwebpremBatch10Tables < ActiveRecord::Migration[7.0]
  def change
    create_reopen_guards
    create_collision_locks
  end

  private

  def create_reopen_guards
    create_table :chartwebprem_reopen_guards, id: :uuid, if_not_exists: true do |t|
      t.integer :tenant_id, null: false
      t.string :ticket_id, null: false
      t.string :guard_state, null: false
      t.boolean :billing_eligible, null: false, default: false
      t.boolean :customer_opted_out, null: false, default: false
      t.timestamps
    end

    add_foreign_key :chartwebprem_reopen_guards, :accounts, column: :tenant_id, on_delete: :cascade, if_not_exists: true
    add_index :chartwebprem_reopen_guards,
              %i[tenant_id ticket_id],
              name: 'idx_cw_reopen_guard_tenant_ticket',
              if_not_exists: true
  end

  def create_collision_locks
    create_table :chartwebprem_collision_locks, id: :uuid, if_not_exists: true do |t|
      t.integer :tenant_id, null: false
      t.string :ticket_id, null: false
      t.string :lock_holder_id, null: false
      t.bigint :expires_at_epoch, null: false
      t.string :draft_sha256, null: false
      t.timestamps
    end

    add_foreign_key :chartwebprem_collision_locks, :accounts, column: :tenant_id, on_delete: :cascade, if_not_exists: true
    add_index :chartwebprem_collision_locks,
              %i[tenant_id ticket_id],
              name: 'idx_cw_collision_lock_tenant_ticket',
              if_not_exists: true
  end
end
