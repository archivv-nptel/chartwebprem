# Partition the same CE files on every runner without depending on runner order.
# File size estimates work when timings are unavailable on a cold CI cache.
module CeSpecShard
  def self.select(files, total:, index:)
    validate!(files.size, total, index)
    weights = Array.new(total, 0)
    selected = []
    files.sort_by { |path, bytes| [-bytes, path] }.each do |path, bytes|
      target = weights.each_index.min_by { |slot| weights[slot] }
      weights[target] += [bytes, 1].max
      selected << path if index == target
    end
    selected.sort
  end

  def self.validate!(count, total, index)
    raise ArgumentError, 'Invalid shard' unless total.positive? && index.between?(0, total - 1)
    raise ArgumentError, 'Not enough spec files for the matrix' if count < total
  end
  private_class_method :validate!
end

if $PROGRAM_NAME == __FILE__
  paths = Dir.glob('spec/**/*_spec.rb', File::FNM_DOTMATCH).select { |file| File.file?(file) }
  files = paths.map { |file| [file, File.size(file)] }
  tests = CeSpecShard.select(files, total: Integer(ENV.fetch('CI_NODE_TOTAL')), index: Integer(ENV.fetch('CI_NODE_INDEX')))
  puts "Running #{tests.size} of #{files.size} CE spec files"
  exec('bundle', 'exec', 'rspec', '--profile=10', '--format', 'progress', '--format', 'json', '--out', 'tmp/rspec_results.json', *tests)
end
