class CreateChartwebpremSlaClocks < ActiveRecord::Migration[8.0]
  def change
    create_clocks
    create_pauses
  end

  private

  def create_clocks
    create_table :chartwebprem_sla_clocks, if_not_exists: true do |t|
      t.references :account, type: :integer, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :conversation, type: :integer, null: false, foreign_key: { on_delete: :cascade }, index: { unique: true }
      t.references :account_user, null: false, foreign_key: { on_delete: :cascade }
      t.references :configuration, type: :uuid, null: false, foreign_key: { to_table: :chartwebprem_feature_states, on_delete: :cascade }
      t.integer :configuration_version, null: false
      t.string :status, null: false
      t.datetime :measured_at, null: false
      t.datetime :deadline_at
      t.datetime :refresh_at
      t.integer :elapsed_seconds, null: false, default: 0
      t.integer :target_seconds, null: false
      t.timestamps
      t.index [:refresh_at, :id], where: 'refresh_at IS NOT NULL'
      t.index [:account_id, :configuration_id]
      t.check_constraint 'elapsed_seconds >= 0 AND target_seconds > 0 AND configuration_version > 0', name: 'cwp_clock_positive'
    end
  end

  def create_pauses
    create_table :chartwebprem_sla_pauses, if_not_exists: true do |t|
      t.references :clock, null: false, foreign_key: { to_table: :chartwebprem_sla_clocks, on_delete: :cascade }
      t.datetime :started_at, null: false
      t.datetime :ended_at
      t.string :reason, null: false
      t.bigint :started_by
      t.bigint :ended_by
      t.timestamps
      t.index :clock_id, unique: true, where: 'ended_at IS NULL', name: 'cwp_one_open_pause'
      t.check_constraint 'ended_at IS NULL OR ended_at >= started_at', name: 'cwp_pause_order'
    end
  end
end
