# This schema is separate from public because schema.rb cannot preserve
# partition bounds. Only provisioning and the monthly maintenance task run DDL.
class Chartwebprem::StorageArchive
  include Chartwebprem::RuntimePrimitives
  TABLE = 'cw_archive.category_rows'.freeze
  SHARDS = 8
  MAX_ROWS = 10_000

  def initialize(connection)
    @db = connection
  end

  def provision(month)
    first = month.to_date.beginning_of_month
    @db.transaction do
      @db.execute('SELECT pg_advisory_xact_lock(210017)')
      @db.execute('CREATE SCHEMA IF NOT EXISTS cw_archive')
      @db.execute(<<~SQL.squish)
        CREATE TABLE IF NOT EXISTS cw_archive.category_rows (
          tenant_id integer NOT NULL REFERENCES public.accounts(id) ON DELETE CASCADE,
          snapshot_id uuid NOT NULL, captured_on date NOT NULL, category_id bigint NOT NULL,
          document jsonb NOT NULL, PRIMARY KEY (tenant_id, captured_on, snapshot_id, category_id)
        ) PARTITION BY HASH (tenant_id)
      SQL
      bound = @db.select_value("SELECT pg_get_partkeydef('cw_archive.category_rows'::regclass)")
      raise ConflictError unless bound == 'HASH (tenant_id)'

      Chartwebprem::ArchiveCleanup.provision(@db)
      SHARDS.times { |index| partition(index, first) }
    end
  end

  def provisioned?(date)
    return false unless @db.data_source_exists?(TABLE) && @db.data_source_exists?('cw_archive.pending_cleanup')

    leaves = Array.new(SHARDS) { |i| "to_regclass(#{q("cw_archive.categories_h#{i}_#{date.strftime('%Y%m')}")})" }
    count = @db.select_value(<<~SQL.squish)
      SELECT count(*) FROM pg_partition_tree('cw_archive.category_rows')
      WHERE isleaf AND relid IN (#{leaves.join(',')})
    SQL
    count == SHARDS
  end

  def insert(snapshot, rows)
    rows.each_slice(100) do |chunk|
      values = chunk.map do |row|
        "(#{key(snapshot)}, #{q(row.fetch('id'))}, #{q(row.to_json)}::jsonb)"
      end
      @db.execute("INSERT INTO cw_archive.category_rows (tenant_id, captured_on, snapshot_id, category_id, document) VALUES #{values.join(',')}")
    end
  end

  def read(snapshot)
    data = @db.select_values(<<~SQL.squish)
      SELECT document::text FROM cw_archive.category_rows
      WHERE #{where_key(snapshot)} ORDER BY category_id LIMIT #{MAX_ROWS + 1}
    SQL
    raise ConflictError if data.size > MAX_ROWS

    data.map { |value| JSON.parse(value) }
  end

  def restore(snapshot, rows)
    @db.execute("DELETE FROM cw_archive.category_rows WHERE #{where_key(snapshot)}")
    insert(snapshot, rows)
    raise ConflictError unless read(snapshot) == rows
  end

  def clear(snapshot)
    @db.execute("DELETE FROM cw_archive.category_rows WHERE #{where_key(snapshot)}")
  end

  private

  def partition(index, first)
    parent = "cw_archive.categories_h#{index}"
    child = "#{parent}_#{first.strftime('%Y%m')}"
    @db.execute(<<~SQL.squish)
      CREATE TABLE IF NOT EXISTS #{parent} PARTITION OF #{TABLE}
      FOR VALUES WITH (MODULUS #{SHARDS}, REMAINDER #{index}) PARTITION BY RANGE (captured_on)
    SQL
    @db.execute("CREATE TABLE IF NOT EXISTS #{child} PARTITION OF #{parent} FOR VALUES FROM (#{q(first)}) TO (#{q(first.next_month)})")
    return if @db.select_value("SELECT EXISTS(SELECT 1 FROM pg_partition_tree('#{TABLE}') WHERE relid=#{q(child)}::regclass AND isleaf)")

    raise ConflictError
  end

  def q(value)
    @db.quote(value)
  end

  def key(snapshot)
    snapshot.values_at('tenant_id', 'captured_on', 'snapshot_id').map { |value| q(value) }.join(', ')
  end

  def where_key(snapshot)
    "(tenant_id, captured_on, snapshot_id) = (#{key(snapshot)})"
  end
end
