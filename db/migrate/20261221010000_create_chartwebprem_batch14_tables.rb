# frozen_string_literal: true

class CreateChartwebpremBatch14Tables < ActiveRecord::Migration[7.0]
  def change
    create_prompt_experiments
    create_troubleshooter_trees
  end

  private

  def create_prompt_experiments
    create_table :chartwebprem_prompt_experiments, id: :uuid, if_not_exists: true do |t|
      t.integer :tenant_id, null: false
      t.string :experiment_key, null: false
      t.string :assigned_arm, null: false
      t.integer :sticky_bucket, null: false
      t.timestamps
    end

    add_foreign_key :chartwebprem_prompt_experiments, :accounts, column: :tenant_id, on_delete: :cascade, if_not_exists: true
    add_index :chartwebprem_prompt_experiments,
              %i[tenant_id experiment_key],
              name: 'idx_cw_prompt_exp_tenant_key',
              if_not_exists: true
  end

  def create_troubleshooter_trees
    create_table :chartwebprem_troubleshooter_trees, id: :uuid, if_not_exists: true do |t|
      t.integer :tenant_id, null: false
      t.string :tree_name, null: false
      t.boolean :pii_collected_before_submit, null: false, default: false
      t.boolean :dead_end_handoff_enabled, null: false, default: true
      t.timestamps
    end

    add_foreign_key :chartwebprem_troubleshooter_trees, :accounts, column: :tenant_id, on_delete: :cascade, if_not_exists: true
    add_index :chartwebprem_troubleshooter_trees,
              %i[tenant_id tree_name],
              name: 'idx_cw_troubleshooter_tenant_name',
              if_not_exists: true
  end
end
