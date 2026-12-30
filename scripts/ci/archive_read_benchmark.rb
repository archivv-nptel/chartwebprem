# Only accepts a new, disposable database on loopback. This is a full dataset,
# not a sample extrapolated to 50M. Run with bundle exec ruby and PGPORT set.
require 'active_record'
require 'active_support/all'
require 'benchmark'
require_relative '../../lib/chartwebprem/runtime_primitives'
require_relative '../../lib/chartwebprem/archive_cleanup'
require_relative '../../lib/chartwebprem/storage_archive'

module ArchiveReadBenchmark
  module_function

  def connect
    raise 'Use a disposable cluster' unless ENV['ARCHIVE_BENCHMARK'] == 'isolated'

    ActiveRecord::Base.establish_connection(adapter: 'postgresql', host: '127.0.0.1', port: Integer(ENV.fetch('PGPORT'), 10),
                                            database: 'cwp_archive_benchmark', username: ENV.fetch('PGUSER'))
    ActiveRecord::Base.connection_pool.with_connection do |db|
      raise 'Use an empty database' if db.tables.any? || db.schema_exists?('cw_archive')

      yield db
    end
  end

  def prepare(db, archive)
    db.execute('CREATE TABLE public.accounts (id integer PRIMARY KEY)')
    db.execute('INSERT INTO public.accounts SELECT generate_series(1, 1000)')
    [Date.new(2026, 1, 1), Date.new(2026, 2, 1)].each { |date| archive.provision(date) }
    500.times do |batch|
      first = batch * 100
      db.execute(<<~SQL.squish)
        INSERT INTO cw_archive.category_rows (tenant_id, captured_on, snapshot_id, category_id, document)
        SELECT (s % 1000) + 1, date '2026-01-01' + ((s / 1000) % 2) * 31,
               lpad(s::text, 32, '0')::uuid, c, jsonb_build_object('account_id', (s % 1000) + 1, 'id', c)
        FROM generate_series(#{first}, #{first + 99}) s CROSS JOIN generate_series(1, 1000) c
        ORDER BY s, c
      SQL
      puts "loaded #{(batch + 1) * 100_000}" if ((batch + 1) % 25).zero?
    end
    db.execute('ANALYZE cw_archive.category_rows')
    count = db.select_value('SELECT count(*) FROM cw_archive.category_rows')
    raise 'Incorrect row count' unless count == 50_000_000

    puts "rows=#{count}"
  end

  def read(archive, number)
    tenant = (number % 1000) + 1
    date = (number / 1000).even? ? '2026-01-01' : '2026-02-01'
    snapshot = { 'tenant_id' => tenant, 'captured_on' => date, 'snapshot_id' => number.to_s.rjust(32, '0') }
    rows = nil
    elapsed = Benchmark.realtime { rows = archive.read(snapshot) }
    raise 'Invalid snapshot' unless rows.size == 1000 && rows.each_with_index.all? { |row, i| row['account_id'] == tenant && row['id'] == i + 1 }

    elapsed * 1000
  end

  def run
    connect do |db|
      archive = Chartwebprem::StorageArchive.new(db)
      prepare(db, archive)
      puts db.select_values(<<~SQL.squish)
        EXPLAIN (ANALYZE, BUFFERS) SELECT document::text FROM cw_archive.category_rows
        WHERE tenant_id=1 AND captured_on='2026-01-01' AND snapshot_id='00000000-0000-0000-0000-000000000000'
        ORDER BY category_id LIMIT 10001
      SQL
      samples = (0...50_000).to_a.sample(1000, random: Random.new(21))
      times = ActiveRecord::Base.uncached { samples.map { |number| read(archive, number) }.sort }
      puts "samples=#{times.size} p50_ms=#{times[499]} p95_ms=#{times[949]} p99_ms=#{times[989]} max_ms=#{times.last}"
      raise 'Indexed read p95 must be below 90 ms' unless times[949] < 90
    end
  end
end

$stdout.sync = true
ArchiveReadBenchmark.run
