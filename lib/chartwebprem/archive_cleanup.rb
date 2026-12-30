# Uploads receive a cleanup ticket before the first byte leaves the process.
# Publishing the manifest cancels the ticket in the same database transaction.
class Chartwebprem::ArchiveCleanup
  include Chartwebprem::RuntimePrimitives

  def self.provision(db)
    db.execute(<<~SQL.squish)
      CREATE TABLE IF NOT EXISTS cw_archive.pending_cleanup (
        tenant_id integer NOT NULL, snapshot_id uuid NOT NULL,
        due_at timestamptz NOT NULL, PRIMARY KEY (tenant_id, snapshot_id)
      )
    SQL
    db.execute('CREATE INDEX IF NOT EXISTS cw_pending_cleanup_due ON cw_archive.pending_cleanup (due_at)')
  end

  def initialize(db)
    @db = db
  end

  def schedule(snapshot, due)
    @db.execute(<<~SQL.squish)
      INSERT INTO cw_archive.pending_cleanup (tenant_id, snapshot_id, due_at)
      VALUES (#{@db.quote(snapshot.fetch('tenant_id'))}, #{@db.quote(snapshot.fetch('snapshot_id'))}, #{@db.quote(due.utc)})
    SQL
  end

  def cancel(snapshot)
    deleted = @db.delete(<<~SQL.squish)
      DELETE FROM cw_archive.pending_cleanup
      WHERE tenant_id=#{@db.quote(snapshot.fetch('tenant_id'))} AND snapshot_id=#{@db.quote(snapshot.fetch('snapshot_id'))}
    SQL
    raise ConflictError unless deleted == 1
  end

  def drain(limit: 100)
    limit.times do
      break unless remove_next
    end
  end

  private

  def remove_next
    @db.transaction(requires_new: true) do
      snapshot = @db.select_one(<<~SQL.squish)
        SELECT tenant_id, snapshot_id FROM cw_archive.pending_cleanup
        WHERE due_at <= CURRENT_TIMESTAMP ORDER BY due_at LIMIT 1 FOR UPDATE SKIP LOCKED
      SQL
      next false unless snapshot

      Chartwebprem::BackupObject.new(snapshot.fetch('tenant_id')).delete(snapshot)
      cancel(snapshot)
      true
    end
  end
end
