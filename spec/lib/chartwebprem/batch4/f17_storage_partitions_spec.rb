require 'rails_helper'

RSpec.describe Chartwebprem::Batch4::F17StoragePartitions do
  let(:account) { create(:account) }
  let(:other) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:portal) { create(:portal, account: account) }
  let(:store) { Chartwebprem::BackupObject.new(account.id) }
  let(:archive) { Chartwebprem::StorageArchive.new(ActiveRecord::Base.connection) }
  let(:cleanup) { Chartwebprem::ArchiveCleanup.new(ActiveRecord::Base.connection) }
  let(:repo) do
    Chartwebprem::Persistence::DomainRepository.new(account: account, user: admin, feature: described_class::FEATURE_ID,
                                                    signing_secret: SecureRandom.hex(32))
  end
  let(:service) { described_class.new(account: account, actor_id: admin.id, repo: repo, objects: store) }
  let(:errors) { Chartwebprem::RuntimePrimitives }
  let(:snapshot) { saved.dig(:payload, 'snapshot') }
  let(:saved) { service.capture(7, 'first').fetch(:record) }
  let(:row) { create(:category, portal: portal, name: "Owner's records") }

  around { |example| with_modified_env('CHARTWEBPREM_ARCHIVE_KEY' => SecureRandom.hex(32)) { example.run } }

  before do
    archive.provision(Date.current)
    row
  end

  after do
    Chartwebprem::StateRecord.where(feature_id: 'operations.R21-F17', tenant_id: account.id).find_each do |item|
      store.delete(item.payload['snapshot'])
    end
  end

  it 'creates idempotent tenant-hash partitions and monthly ranges' do
    archive.provision(Date.current)
    archive.provision(Date.current.next_month)
    sql = "SELECT count(*) FROM pg_partition_tree('cw_archive.category_rows') WHERE isleaf"
    expect(ActiveRecord::Base.connection.select_value(sql)).to eq(16)
    expect(archive.read(snapshot).pluck('name')).to eq([row.name])
    expect(archive.read(snapshot.merge('tenant_id' => other.id))).to eq([])
  end

  it 'restores the encrypted object into an isolated archive without changing live categories' do
    create(:category, portal: create(:portal, account: other))
    expect(saved[:payload]['count']).to eq(1)
    archive.clear(snapshot)
    row.update!(name: 'Live name')
    expect(service.get(saved[:id])[:archive_matches]).to be(false)
    service.restore(saved[:id], 1)
    expect(service.get(saved[:id])[:archive_matches]).to be(true)
    expect(archive.read(snapshot).first.fetch('name')).to eq("Owner's records")
    expect(row.reload.name).to eq('Live name')
    expect { service.restore(saved[:id], 1) }.to raise_error(errors::ConflictError)
  end

  it 'rejects stale digests, a different tenant, a missing object or a changed encryption key' do
    snap = snapshot
    expect { store.download(snap, '0' * 64) }.to raise_error(errors::ConflictError)
    expect { store.download(snap.merge('tenant_id' => other.id), '') }.to raise_error(errors::ConflictError)
    with_modified_env('CHARTWEBPREM_ARCHIVE_KEY' => SecureRandom.hex(32)) do
      expect { service.restore(saved[:id], 1) }.to raise_error(errors::ConflictError)
    end
    store.delete(snap)
    expect { service.restore(saved[:id], 1) }.to raise_error(errors::CircuitOpenError)
    expect(service.get(saved[:id])[:version]).to eq(1)
  end

  it 'enforces retention, removes expired files and prevents resurrection' do
    snap = snapshot
    expect { service.expire(saved[:id], 1) }.to raise_error(errors::ConflictError)
    travel 8.days do
      service.expire(saved[:id], 1)
      expect(archive.read(snap)).to be_empty
      expect { service.get(saved[:id]) }.to raise_error(errors::NotFoundError)
      expect(store.download(snap, saved[:payload]['object_sha256']).size).to eq(1)
      expire_uploads
      cleanup.drain
      expect { store.download(snap, saved[:payload]['object_sha256']) }.to raise_error(errors::CircuitOpenError)
      expect { service.capture(7, 'first') }.to raise_error(errors::ConflictError)
    end
  end

  it 'refuses to publish a verified receipt for corrupt bytes' do
    allow(ActiveStorage::Blob.service).to receive(:download).and_yield('corrupt')
    expect { service.capture(7, 'bad') }.to raise_error(errors::ConflictError)
    expect(service.list).to be_empty
    expire_uploads
    expect(ActiveStorage::Blob.service).to receive(:delete).once.and_call_original
    cleanup.drain
    cleanup.drain
  end

  def expire_uploads
    ActiveRecord::Base.connection.execute('UPDATE cw_archive.pending_cleanup SET due_at=CURRENT_TIMESTAMP')
  end

  it 'retains a durable cleanup ticket if the database receipt cannot be committed' do
    allow(repo).to receive(:create_state).and_raise(errors::ConflictError)
    expect { service.capture(14, 'aborted') }.to raise_error(errors::ConflictError)
    expect(service.list).to be_empty
    expire_uploads
    expect(ActiveStorage::Blob.service).to receive(:delete).once.and_call_original
    cleanup.drain
    expect(ActiveRecord::Base.connection.select_value('SELECT count(*) FROM cw_archive.category_rows')).to eq(0)
  end

  it 'checks the exact UTC month before uploading and recovers after provisioning' do
    next_month = Time.current.utc.next_month.beginning_of_month
    travel_to next_month do
      expect { service.capture(30, 'rollover') }.to raise_error(errors::CircuitOpenError)
      expect(ActiveRecord::Base.connection.select_value('SELECT count(*) FROM cw_archive.pending_cleanup')).to eq(0)
      archive.provision(next_month)
      expect(service.capture(30, 'rollover').dig(:record, :payload, 'snapshot', 'captured_on')).to eq(next_month.to_date.iso8601)
    end
  end

  it 'blocks writes during an outage and refuses unsafe retention values' do
    [1, 4000, '7', 7.5].each { |value| expect { service.capture(value, 'test') }.to raise_error(errors::ValidationError) }
    registry = errors::TenantDegradedRegistry.new
    registry.set(account.id, true)
    expect { service.capture(7, 'test') }.to raise_error(errors::CircuitOpenError)
    expect(service.list).to be_empty
  ensure
    registry.set(account.id, false)
  end
end
