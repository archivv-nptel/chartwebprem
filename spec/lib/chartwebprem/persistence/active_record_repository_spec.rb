require 'rails_helper'

RSpec.describe 'Chartwebprem::Persistence::ActiveRecordRepository' do
  # Independent PostgreSQL connections need to see committed memberships.
  self.use_transactional_tests = false

  # Resolve the current repository and its exception constants together after a Rails reload.
  let(:repository_class) { Chartwebprem::Persistence::ActiveRecordRepository }
  let!(:account) { create(:account) }
  let!(:admin) { create(:user, account: account, role: :administrator) }
  let(:scope) { { tenant_id: account.id, actor_id: admin.id, feature_id: 'R21-F01', signing_secret: SecureRandom.hex(48) } }

  after do
    perform_enqueued_jobs(only: ActiveRecord::DestroyAssociationAsyncJob) do
      account.destroy! unless account.destroyed?
      admin.destroy!
    end
  end

  def race
    barrier = Concurrent::CyclicBarrier.new(2)
    arguments = scope
    workers = Array.new(2) do |index|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          repository = repository_class.new(**arguments)
          raise 'Second database writer did not arrive' unless barrier.wait(10)

          yield repository, index
        end
      end
    end
    workers.map(&:value)
  end

  def create_record(repository)
    repository.create_state(entity_key: 'desk', payload: { 'queue' => 'support' }, idempotency_key: 'one-request')
  end

  it 'persists one record and one receipt when two workers submit the same request' do
    responses = race { |repository, _| create_record(repository) }
    expect(responses.map(&:last)).to contain_exactly(:created, :ok)
    expect(responses.map { |row, _| row.id }.uniq.size).to eq(1)

    ActiveRecord::Base.uncached do
      expect(Chartwebprem::IdempotencyRecord.where(tenant_id: account.id).count).to eq(1)
      expect(Chartwebprem::UsageLedger.where(tenant_id: account.id).sum(:units)).to eq(1)
      expect(Chartwebprem::AuditChainEntry.where(tenant_id: account.id).count).to eq(1)
    end
  end

  it 'rejects a competing stale update without a second usage entry or a forked chain' do
    repo = repository_class.new(**scope)
    record, = create_record(repo)
    outcomes = race do |writer, index|
      writer.update_state(id: record.id, expected_version: 1, payload: { 'writer' => index }, status: 'active')
      :saved
    rescue Chartwebprem::RuntimePrimitives::ConflictError
      :conflict
    end
    expect(outcomes).to contain_exactly(:saved, :conflict)

    ActiveRecord::Base.uncached do
      expect(record.reload.version).to eq(2)
      expect(repo.total_usage).to eq(2)
      expect(repo.verify_audit!).to eq(Chartwebprem::AuditChainEntry.find_by!(tenant_id: account.id, sequence: 2).entry_hash)
    end
  end

  it 'cascades settings and receipts on account deletion, including read-only ledgers' do
    create_record(repository_class.new(**scope))
    perform_enqueued_jobs(only: ActiveRecord::DestroyAssociationAsyncJob) { account.destroy! }
    [Chartwebprem::StateRecord, Chartwebprem::IdempotencyRecord, Chartwebprem::UsageLedger, Chartwebprem::AuditChainEntry].each do |model|
      expect(model.exists?(tenant_id: account.id)).to be(false)
    end
  end
end
