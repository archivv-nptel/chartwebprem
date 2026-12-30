require 'rails_helper'
require_relative '../../../../sdk/v1/client'

RSpec.describe Chartwebprem::Batch4::F16SdkGrants do
  include ActiveJob::TestHelper

  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:repo) do
    Chartwebprem::Persistence::DomainRepository.new(account: account, user: admin, feature: described_class::FEATURE_ID,
                                                    signing_secret: SecureRandom.hex(32))
  end
  let(:service) { described_class.new(repo: repo, tenant_id: account.id, actor_id: admin.id) }
  let(:input) { { 'name' => 'Support', 'scopes' => %w[read:conversations], 'ttl_seconds' => 60 } }
  let(:issued) { service.create_grant(input, 'key') }
  let(:token) { issued.fetch(:issued_token_once) }
  let(:auth) { Chartwebprem::SdkAuthorization.new("Bearer #{token}", account.id) }
  let(:errors) { Chartwebprem::RuntimePrimitives }

  it 'publishes hashed artifacts for the selected languages and exactly one secret' do
    expect(issued.dig(:record, :payload, 'sdk_manifests').keys).to match_array(described_class::ALLOWED_TARGETS)
    expect(issued.dig(:event, 'type')).to eq(described_class::EVENT_TYPE)
    expect(service.create_grant(input, 'key')).not_to have_key(:issued_token_once)
    expect(service.list.to_json).not_to include('token_sha256')
    expect(auth.verify('read:conversations').payload.to_json).not_to include(token.split('.').last)
    expect(repo.total_usage(tenant_id: account.id, feature_id: described_class::FEATURE_ID)).to eq(1)
  end

  it 'fails at the exact expiry boundary and rejects invalid, forged and out-of-scope grants' do
    expect { auth.verify('write:conversations') }.to raise_error(errors::ForbiddenError)
    expect do
      Chartwebprem::SdkAuthorization.new("Bearer #{token}", account.id + 1).verify('read:conversations')
    end.to raise_error(errors::AuthorizationError)
    fake = "#{token.split('.').first}.#{SecureRandom.hex(32)}"
    expect do
      Chartwebprem::SdkAuthorization.new("Bearer #{fake}", account.id).verify('read:conversations')
    end.to raise_error(errors::AuthorizationError)
    travel_to(Time.zone.at(issued.dig(:record, :payload, 'expires_at'))) do
      expect { auth.verify('read:conversations') }.to raise_error(errors::AuthorizationError)
    end
  end

  it 'rejects invalid grants before creating a state record' do
    invalid = [{ 'scopes' => [] }, { 'scopes' => ['all'] }, { 'sdk_targets' => ['js'] }, { 'ttl_seconds' => 59 },
               { 'ttl_seconds' => 7_776_001 }, { 'ttl_seconds' => 90.0 }, { 'name' => ' ' }, { 'name' => 'a' * 129 }]
    invalid.each do |changes|
      expect { service.create_grant(input.merge(changes), 'key') }.to raise_error(errors::ValidationError)
    end
    expect(service.list).to be_empty
  end

  it 'refuses insecure Ruby client origins' do
    %w[http://example.org https://user@example.org https://example.org/other].each do |origin|
      expect { ChartWebPremClient.new(origin, 'unused') }.to raise_error(ArgumentError)
    end
  end

  it 'rejects unversioned changes to the published wire contracts' do
    expected = {
      'openapi.json' => '4b015e1fd843daf3f1314ba15b4e2dbe0f8e13cd9731f67f63c3eace20a7e330',
      'account.proto' => '59a35f0ccc96c2cde547573e0682bc99c23efa830e627cd0f89b62888509d385'
    }
    expected.each do |file, digest|
      expect(Digest::SHA256.file(Rails.root.join('sdk/v1', file)).hexdigest).to eq(digest)
    end
  end

  it 'checks every field number and the service descriptors against the frozen protocol' do
    expect(Chartwebprem::SdkRpc.service_name).to eq('meridian.chartwebprem.v1.AccountGateway')
    version = Chartwebprem::SdkGateway::SCHEMA.dig('info', 'version')
    expect(version).to eq('1.0.0')
    expect(Chartwebprem::SdkRpc.rpc_descs.keys.map { |name| name.to_s.underscore }).to match_array(Chartwebprem::SdkGateway::METHODS.keys)
    Chartwebprem::SdkProtocol::TYPES.each do |name, type|
      props = Chartwebprem::SdkGateway::SCHEMA.dig('components', 'schemas', name, 'properties')
      props.each { |key, field| expect(type.descriptor.lookup(key).number).to eq(field['x-field']) }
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
      suite.new(repo: repo, tenant_id: account.id, actor_id: admin.id).create_grant(input, 'same-key')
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
      records = calls.map(&:value)
      expect(records.count { |item| item[:issued_token_once] }).to eq(1)
      rows = records.map { |item| item[:record].merge(replayed: item[:replayed]) }
      scope = { tenant_id: account.id, feature_id: 'operations.R21-F16' }
      expect(rows.pluck(:id).uniq.size).to eq(1)
      expect(rows.pluck(:replayed)).to contain_exactly(false, true)
      expect(Chartwebprem::AuditChainEntry.where(scope).count).to eq(1)
      expect(Chartwebprem::UsageLedger.where(scope).sum(:units)).to eq(1)
    end
  end
end
