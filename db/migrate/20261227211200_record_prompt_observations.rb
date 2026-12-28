class RecordPromptObservations < ActiveRecord::Migration[8.0]
  def change
    create_table :chartwebprem_prompt_observations, if_not_exists: true do |t|
      t.integer :tenant_id, null: false
      t.uuid :assignment_id, null: false
      t.uuid :receipt_id, null: false
      t.string :outcome
      t.datetime :measured_at
      t.timestamps
      t.index %i[tenant_id assignment_id], unique: true, name: :unique_prompt_presentation
      t.index :receipt_id, unique: true
      t.check_constraint '(outcome IS NULL AND measured_at IS NULL) OR ' \
                         "(outcome IS NOT NULL AND outcome IN ('deflected','assisted') AND measured_at IS NOT NULL)",
                         name: :valid_prompt_outcome
    end
    references = { accounts: :tenant_id, chartwebprem_prompt_experiments: :assignment_id, chartwebprem_operation_receipts: :receipt_id }
    references.each do |parent, column|
      add_foreign_key :chartwebprem_prompt_observations, parent, column: column, on_delete: :cascade, if_not_exists: true
    end
  end
end
