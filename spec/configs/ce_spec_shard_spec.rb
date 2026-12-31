require 'rails_helper'
require_relative '../../scripts/ci/ce_spec_shard'

RSpec.describe CeSpecShard do
  let(:job) { YAML.safe_load(Rails.root.join('.github/workflows/run_foss_spec.yml').read).dig('jobs', 'backend-tests') }
  let(:matrix) { job.dig('strategy', 'matrix') }
  let(:total) { matrix.fetch('ci_node_total').sole }
  let(:indices) { matrix.fetch('ci_node_index') }

  it 'runs every file once under a complete matrix with failure reporting enabled' do
    expect(indices.sort).to eq((0...total).to_a)
    expect(job.dig('strategy', 'fail-fast')).to be(false)
    step = job.fetch('steps').find { |item| item['run'] == 'ruby scripts/ci/ce_spec_shard.rb' }
    expect(step.fetch('continue-on-error', false)).to be(false)
    expect(step.fetch('env').keys).to include('CI_NODE_TOTAL', 'CI_NODE_INDEX')
    files = (1..137).to_h { |number| ["spec/path #{number}_spec.rb", number % 11] }
    groups = indices.map { |index| described_class.select(files, total: total, index: index) }
    expect(groups).to all(be_present)
    expect(groups.flatten.sort).to eq(files.keys.sort)
  end

  it 'balances large files and is independent of enumeration order' do
    files = { 'c' => 2, 'd' => 1, 'a' => 100, 'b' => 99 }
    first = described_class.select(files, total: 2, index: 0)
    expect(first).to eq(%w[a d])
    expect(described_class.select(files.to_a.reverse, total: 2, index: 0)).to eq(first)
    expect(described_class.select(files, total: 2, index: 1)).to eq(%w[b c])
  end

  it 'fails instead of silently accepting a missing or empty shard' do
    expect { described_class.select({}, total: 1, index: 0) }.to raise_error(ArgumentError)
    expect { described_class.select({ 'a' => 1 }, total: 1, index: 1) }.to raise_error(ArgumentError)
    expect { described_class.select({}, total: 0, index: 0) }.to raise_error(ArgumentError)
  end
end
