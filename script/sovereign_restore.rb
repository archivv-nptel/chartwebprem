# frozen_string_literal: true

require 'securerandom'

# Restoring over the live database leaves relations created by newer migrations.
# Stage a whole database first, then exchange names in one transaction.
class SovereignRestore
  def initialize(database)
    raise ArgumentError unless database.match?(/\A[a-zA-Z0-9_-]{1,63}\z/)
    raise ArgumentError if %w[postgres template0 template1].include?(database.downcase)

    @database = database
    suffix = SecureRandom.hex(10)
    @candidate = "cwp_restore_#{suffix}"
    @retained = "cwp_pre_rollback_#{suffix}"
  end

  def restore(snapshot)
    yield 'createdb', '--maintenance-db=postgres', '--template=template0', @candidate
    yield 'pg_restore', '--exit-on-error', '--single-transaction', '--dbname', @candidate, snapshot
    yield 'psql', '-X', '--dbname=postgres', '--set=ON_ERROR_STOP=1', '--single-transaction', '--command', exchange
    warn "Previous database retained as #{@retained}"
    @retained
  end

  private

  def exchange
    # A connected writer makes ALTER DATABASE fail, rolling both names back.
    %(ALTER DATABASE "#{@database}" RENAME TO "#{@retained}"; ALTER DATABASE "#{@candidate}" RENAME TO "#{@database}";)
  end
end
