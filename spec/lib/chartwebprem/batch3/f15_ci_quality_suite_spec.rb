require 'rails_helper'

RSpec.describe Chartwebprem::Batch3::F15CiQualitySuite do
  let(:contract) { described_class::CONTRACT }
  let(:candidate) { contract.schema }
  let(:checker) { contract.new }
  let(:invalid) { Chartwebprem::RuntimePrimitives::ValidationError }

  it 'allows optional input extensions and checks the pinned consumer and producer' do
    expect(checker.compare(candidate)).to be_empty
    candidate['properties']['note'] = { 'type' => 'string' }
    expect(checker.compare(candidate)).to be_empty
  end

  it 'detects nested removals, changed item types and newly required fields' do
    candidate['properties']['ids']['items']['type'] = 'string'
    candidate['properties']['fields']['properties'].delete('status')
    candidate['properties']['fields']['required'] = ['team_id']
    changes = checker.compare(candidate)
    expect(changes.pluck('kind')).to contain_exactly('type_changed', 'removed_field', 'new_required_field', 'consumer_rejected')
    expect(changes.pluck('path')).to include('$.fields.status', '$.ids[]', '$.fields.team_id')
  end

  it 'rejects narrowing an enum even when the example remains valid' do
    candidate.dig('properties', 'fields', 'properties', 'status', 'enum').delete('pending')
    expect(checker.compare(candidate).pluck('kind')).to eq(['enum_narrowed'])
  end

  it 'bounds schema depth and rejects open-ended references and malformed keys' do
    deep = 10.times.reduce(candidate) { |child, _| { 'type' => 'array', 'items' => child } }
    [deep, {}, nil, { '$ref' => 'https://other.example' }, candidate.merge('required' => ['missing'])].each do |schema|
      expect { checker.compare(schema) }.to raise_error(invalid)
    end
  end

  it 'uses nearest rank p95 and fails at the exact latency limit' do
    expect(described_class.measure(([1] * 19) + [999])).to include('p95_ms' => 1, 'within_budget' => true)
    expect(described_class.measure(([1] * 18) + [250, 999])).to include('p95_ms' => 250, 'within_budget' => false)
  end

  it 'refuses partial, nonfinite and oversized load samples' do
    [[], [1] * 19, [1] * 1001, [Float::NAN] * 20, [-1] * 20].each do |measurements|
      expect { described_class.measure(measurements) }.to raise_error(invalid)
    end
  end

  context 'with independent PostgreSQL connections' do
    self.use_transactional_tests = false

    let!(:account) { create(:account) }
    let!(:admin) { create(:user, account: account, role: :administrator) }
    let(:secret) { SecureRandom.hex(40) }

    after do
      perform_enqueued_jobs(only: ActiveRecord::DestroyAssociationAsyncJob) do
        account.destroy! unless account.destroyed?
        admin.destroy!
      end
    end

    def submit
      suite = described_class
      repo = Chartwebprem::Persistence::DomainRepository.new(account: account, user: admin, feature: suite::FEATURE_ID, signing_secret: secret)
      suite.new(repo: repo, tenant_id: account.id, actor_id: admin.id).create_snapshot(suite::CONTRACT.schema, 'same-key')
    end

    it 'returns the winning ID to both callers and records one unit and one audit event' do
      barrier = Concurrent::CyclicBarrier.new(2)
      calls = Array.new(2) do
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            raise 'Concurrent reader unavailable' unless barrier.wait(10)

            submit
          end
        end
      end
      rows = calls.map(&:value)
      scope = { tenant_id: account.id, feature_id: 'operations.R21-F15' }
      expect(rows.pluck(:id).uniq.size).to eq(1)
      expect(rows.pluck(:replayed)).to contain_exactly(false, true)
      expect(Chartwebprem::AuditChainEntry.where(scope).count).to eq(1)
      expect(Chartwebprem::UsageLedger.where(scope).sum(:units)).to eq(1)
    end
  end
end
