class AlignCaptainFeatureFlags < ActiveRecord::Migration[8.0]
  REPLY = 1 << 18
  OLD_CAPTAIN = 255 << 18
  NEW_CAPTAIN = 255 << 19

  def up
    lock_accounts
    return unless in_use?(REPLY | NEW_CAPTAIN)

    case source
    when 'captain_v1'
      check_unused!(1 << 26)
      shift(OLD_CAPTAIN, '<<')
    when 'reply_lock'
      check_unused!(NEW_CAPTAIN)
    else
      raise ActiveRecord::MigrationError, 'Verify the original feature flag layout before allocating bits 18 to 26'
    end
  end

  def down
    lock_accounts
    return unless in_use?(REPLY | NEW_CAPTAIN)

    case source
    when 'captain_v1'
      check_unused!(REPLY)
      shift(NEW_CAPTAIN, '>>')
    when 'reply_lock'
      check_unused!(NEW_CAPTAIN)
    else
      raise ActiveRecord::IrreversibleMigration, 'Remove new entitlements or restore the verified original layout before rollback'
    end
  end

  private

  def source
    ENV.fetch('CHARTWEBPREM_PREVIOUS_FLAG_LAYOUT', '')
  end

  def lock_accounts
    execute 'LOCK TABLE accounts IN SHARE ROW EXCLUSIVE MODE'
  end

  def in_use?(mask)
    select_value("SELECT EXISTS (SELECT 1 FROM accounts WHERE feature_flags_ext_1 & #{mask} <> 0)")
  end

  def check_unused!(mask)
    raise ActiveRecord::MigrationError, 'The account masks do not fit this layout' if in_use?(mask)
  end

  def shift(mask, direction)
    execute <<~SQL.squish
      UPDATE accounts SET feature_flags_ext_1 =
        (feature_flags_ext_1 & ~#{mask}::bigint) | ((feature_flags_ext_1 & #{mask}) #{direction} 1)
      WHERE (feature_flags_ext_1 & #{mask}) <> 0
    SQL
  end
end
