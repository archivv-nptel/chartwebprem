# frozen_string_literal: true

require_relative 'sovereign_restore'
require_relative '../lib/chartwebprem'
require_relative '../lib/chartwebprem/sovereign_manifest'

# Run from the operator's private, read-only release directory after packaging.
class OfflineRelease
  FORMAT = Chartwebprem::SovereignManifest

  def initialize(tenant)
    raise FORMAT::Invalid unless tenant.match?(/\A[1-9]\d*\z/)

    @signer = FORMAT.new(tenant, ENV.fetch("CHARTWEBPREM_AIRGAP_KEY_#{tenant}"))
  end

  def pack(version, images)
    pins = images.uniq.sort
    raise FORMAT::Invalid unless FORMAT::VERSION.match?(version.to_s)

    @signer.validate_images(pins)
    pins.each { |pin| run('docker', 'pull', pin) }
    run('docker', 'image', 'save', '--output', 'images.tar', *pins)
    release = @signer.pack(version, pins, checksums)
    File.write('manifest.json', JSON.generate(release), mode: 'wx')
    release
  end

  def verify
    @manifest = JSON.parse(File.read('manifest.json'))
    release = @signer.verify(@manifest)
    raise FORMAT::Invalid unless checksums == release['files']

    release
  end

  def execute(plan_path)
    start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    verify
    plan = JSON.parse(File.read(plan_path))
    data = @signer.open_envelope(plan, 'plan')
    digest = Digest::SHA256.hexdigest(@manifest.fetch('signature'))
    raise FORMAT::Invalid unless digest == data['digest'] && ENV.fetch('OFFLINE_CONFIRM') == digest

    dispatch(data, digest)
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
    @signer.receipt(plan, (elapsed * 1000).ceil)
  end

  private

  def checksums
    FORMAT::FILES.to_h do |path|
      raise FORMAT::Invalid unless File.file?(path) && !File.symlink?(path) && File.size?(path)

      [path, Digest::SHA256.file(path).hexdigest]
    end
  end

  def run(*)
    stripped = {}
    ENV.each_key { |key| stripped[key] = nil if key.start_with?('CHARTWEBPREM_') }
    system(stripped, *, out: $stderr, exception: true)
  end

  def dispatch(data, digest)
    raise FORMAT::Invalid unless %w[helm compose].include?(ENV.fetch('OFFLINE_DRIVER'))

    @digest = digest
    @target = deployment_target
    directory = File.realpath(ENV.fetch('OFFLINE_STATE'))
    snapshot = File.join(directory, "#{digest}.dump")
    File.open(File.join(directory, 'deployment.lock'), 'a', 0o600) do |lock|
      raise FORMAT::Invalid unless lock.flock(File::LOCK_EX | File::LOCK_NB)

      reconcile(directory, snapshot, data)
    end
  end

  def deployment_target
    db = ENV.fetch('PGDATABASE')
    raise FORMAT::Invalid unless db.match?(/\A[a-zA-Z0-9_-]+\z/)

    fields = %w[OFFLINE_DRIVER PGHOST PGPORT PGDATABASE DOCKER_HOST KUBECONFIG]
    Digest::SHA256.hexdigest(JSON.generate(ENV.values_at(*fields)))
  end

  def reconcile(directory, snapshot, data)
    @active = File.join(directory, "#{@target}.active")
    @previous = File.read(@active).strip if File.exist?(@active)
    revision = Digest::SHA256.hexdigest(data.fetch('revision'))
    marker = File.join(directory, "#{@digest}-#{revision}.started")
    File.write(marker, data.fetch('action'), mode: 'wx')
    current = data.fetch('action') == 'apply' ? install(snapshot) : rollback(snapshot)
    File.write("#{@active}.tmp", current)
    File.rename("#{@active}.tmp", @active)
  end

  def install(snapshot)
    raise FORMAT::Invalid if File.exist?(snapshot)

    run('pg_dump', '--format=custom', '--file', "#{snapshot}.tmp")
    File.rename("#{snapshot}.tmp", snapshot)
    record = @signer.checkpoint(@digest, @previous, Digest::SHA256.file(snapshot).hexdigest, @target)
    File.write("#{snapshot}.json", JSON.generate(record), mode: 'wx')
    run('docker', 'load', '--input', 'images.tar')
    run('psql', '-X', '--single-transaction', '--set', 'ON_ERROR_STOP=1', '--file', 'migrations.sql')
    deploy
    @digest
  end

  def deploy
    if ENV.fetch('OFFLINE_DRIVER') == 'compose'
      run('docker', 'compose', '-p', 'chartwebprem', '-f', 'compose.yaml', 'up', '--pull', 'never', '--no-build', '--wait', '--wait-timeout', '90')
    else
      run('helm', 'upgrade', '--install', 'chartwebprem', './chart.tgz', '--atomic', '--wait', '--timeout', '90s')
    end
  end

  def verify_restore(snapshot)
    raise FORMAT::Invalid unless @previous == @digest

    signed = JSON.parse(File.read("#{snapshot}.json"))
    record = @signer.open_envelope(signed, 'checkpoint')
    expected = [@digest, @target, Digest::SHA256.file(snapshot).hexdigest]
    raise FORMAT::Invalid unless record.values_at('current', 'target', 'checksum') == expected
    raise FORMAT::Invalid unless record['previous'] == Digest::SHA256.hexdigest(@manifest.fetch('signature'))

    record['previous']
  end

  def rollback(snapshot)
    previous = File.realpath(ENV.fetch('OFFLINE_PREVIOUS'))
    raise FORMAT::Invalid unless File.file?(snapshot) && previous != Dir.pwd

    target = Dir.chdir(previous) do
      verify
      prior = verify_restore(snapshot)
      run('docker', 'load', '--input', 'images.tar')
      SovereignRestore.new(ENV.fetch('PGDATABASE')).restore(snapshot) { |*command| run(*command) }
      deploy
      prior
    end
    File.rename(snapshot, "#{snapshot}.restored")
    File.rename("#{snapshot}.json", "#{snapshot}.restored.json")
    target
  end
end

if $PROGRAM_NAME == __FILE__
  File.umask(0o077)
  cli = OfflineRelease.new(ENV.fetch('OFFLINE_TENANT'))
  result = case ARGV.shift
           when 'pack' then cli.pack(ARGV.shift, ARGV)
           when 'verify' then cli.verify
           when 'execute' then cli.execute(ARGV.fetch(0))
           else abort 'Expected pack VERSION IMAGE..., verify, or execute PLAN.json'
           end
  puts JSON.generate(result)
end
