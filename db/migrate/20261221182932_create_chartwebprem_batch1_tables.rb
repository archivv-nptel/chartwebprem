# frozen_string_literal: true

class CreateChartwebpremBatch1Tables < ActiveRecord::Migration[7.0]
  def change
    reversible do |dir|
      dir.up do
        legacy = connection.tables.grep(/\Achartwebprem_/)
        raise ActiveRecord::MigrationError, 'Reconcile existing ChartWebPrem tables before adopting the foundation' if legacy.any?
      end
    end
    create_feature_states
    create_idempotency_records
    create_usage_ledgers
    create_audit_chains
  end

  private

  def create_feature_states
    create_table :chartwebprem_feature_states, id: :uuid, if_not_exists: true do |t|
      t.integer :tenant_id, null: false
      t.string :feature_id, null: false
      t.string :entity_key, null: false
      t.integer :version, null: false, default: 1
      t.string :status, null: false, default: 'active'
      t.jsonb :payload, null: false, default: {}
      t.string :created_by, null: false
      t.timestamps
    end

    add_foreign_key :chartwebprem_feature_states, :accounts, column: :tenant_id, on_delete: :cascade, if_not_exists: true
    add_index :chartwebprem_feature_states,
              %i[tenant_id feature_id created_at],
              name: 'idx_cw_states_tenant_feature',
              if_not_exists: true

    add_index :chartwebprem_feature_states, %i[tenant_id feature_id entity_key],
              unique: true, name: 'idx_cw_unique_entity', if_not_exists: true
  end

  def create_idempotency_records
    create_table :chartwebprem_idempotency_records, id: :uuid, if_not_exists: true do |t|
      t.integer :tenant_id, null: false
      t.string :feature_id, null: false
      t.string :idempotency_key, null: false
      t.uuid :state_id, null: false
      t.string :request_digest, null: false, limit: 64
      t.timestamps
    end

    add_foreign_key :chartwebprem_idempotency_records, :accounts, column: :tenant_id, on_delete: :cascade, if_not_exists: true
    add_index :chartwebprem_idempotency_records,
              %i[tenant_id feature_id idempotency_key],
              unique: true,
              name: 'idx_cw_idempotency_unique',
              if_not_exists: true
  end

  def create_usage_ledgers
    create_table :chartwebprem_usage_ledgers, id: :uuid, if_not_exists: true do |t|
      t.integer :tenant_id, null: false
      t.string :feature_id, null: false
      t.string :actor_id, null: false
      t.integer :units, null: false
      t.string :operation, null: false
      t.timestamps
    end

    add_foreign_key :chartwebprem_usage_ledgers, :accounts, column: :tenant_id, on_delete: :cascade, if_not_exists: true
    add_index :chartwebprem_usage_ledgers,
              %i[tenant_id feature_id],
              name: 'idx_cw_usage_tenant_feature',
              if_not_exists: true
  end

  def create_audit_chains
    create_table :chartwebprem_audit_chains, id: :uuid, if_not_exists: true do |t|
      t.integer :tenant_id, null: false
      t.string :feature_id, null: false
      t.string :actor_id, null: false
      t.string :action, null: false
      t.bigint :sequence, null: false
      t.string :prev_hash, null: false
      t.string :entry_hash, null: false
      t.string :signature, null: false
      t.jsonb :payload, null: false, default: {}
      t.timestamps
    end

    add_foreign_key :chartwebprem_audit_chains, :accounts, column: :tenant_id, on_delete: :cascade, if_not_exists: true
    add_index :chartwebprem_audit_chains, %i[tenant_id feature_id sequence], unique: true, name: 'idx_cw_audit_sequence', if_not_exists: true
    add_index :chartwebprem_audit_chains,
              %i[tenant_id feature_id created_at],
              name: 'idx_cw_audit_tenant_feature',
              if_not_exists: true
  end
end
