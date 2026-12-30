namespace :chartwebprem do
  desc 'Provision this month and next month for hash-partitioned category archives'
  task provision_archive: :environment do
    ActiveRecord::Base.connection_pool.with_connection do |connection|
      archive = Chartwebprem::StorageArchive.new(connection)
      today = Time.now.utc.to_date
      [today, today.next_month].each { |month| archive.provision(month) }
    end
  end

  desc 'Remove expired backups and abandoned uploads with durable retries'
  task cleanup_archive: :environment do
    ActiveRecord::Base.connection_pool.with_connection do |connection|
      Chartwebprem::ArchiveCleanup.new(connection).drain
    end
  end
end
