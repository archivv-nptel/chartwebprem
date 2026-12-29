require 'rails_helper'

RSpec.describe Chartwebprem::Batch3::F13CloudeventsBridge do
  let(:account) { create(:account) }
  let(:key) { SecureRandom.hex(32) }
  let(:tenant) { account.id }
  let(:policy) { create(:assignment_policy, account: account) }
  let(:job) { Chartwebprem::WorkflowDeliveryJob }
  let(:transport) { Chartwebprem::ContractTransport }
  let(:row) { described_class.events(tenant).first! }
  let(:receiver) { Chartwebprem::WorkflowReceiver.new }
  let(:destination) { 'https://workflow.example.test/event' }

  around do |example|
    with_modified_env('CHARTWEBPREM_R03_ACCOUNTS' => tenant.to_s, 'CHARTWEBPREM_R03_URL' => destination,
                      'CHARTWEBPREM_R03_SIGNING_KEY' => key) { example.run }
  end

  def deliver
    job.perform_now(tenant)
  end

  def receipt
    digest = Digest::SHA256.hexdigest(Chartwebprem::WorkflowReceiver.encode(row.payload['event']))
    { 'id' => row.id, 'tenantid' => tenant.to_s, 'status' => 'accepted', 'sha256' => digest,
      'signature' => OpenSSL::HMAC.hexdigest('SHA256', key, "accepted.#{tenant}.#{row.id}.#{digest}") }
  end

  it 'writes CloudEvents atomically and excludes descriptions and names' do
    policy.update!(description: 'private')
    policy.destroy!
    data = described_class.events(tenant).order(:created_at).map { |record| record.payload.fetch('event') }
    expect(data.map { |item| item.dig('data', 'operation') }).to eq(%w[created updated deleted])
    expect(data.first).to include('tenantid' => tenant.to_s, 'type' => described_class::EVENT_TYPE, 'specversion' => '1.0')
    expect(data.first['data']).to include('contract' => 'contracts.workflow.cloudevents.v1')
    expect(data.to_json).not_to include('private', policy.name)
  end

  it 'rolls back capture with its parent and does not emit for unconfigured accounts' do
    Account.transaction do
      policy
      raise ActiveRecord::Rollback
    end
    other = create(:assignment_policy)
    expect(described_class.events(tenant)).to be_empty
    expect(described_class.events(other.account_id)).to be_empty
  end

  it 'does not accept a caller-selected, insecure or redirected endpoint' do
    %w[http://host https://user@host/path https://host/path?key=abc].each do |url|
      with_modified_env('CHARTWEBPREM_R03_URL' => url) do
        expect { receiver.destination }.to raise_error(transport::Unavailable)
      end
    end
  end

  it 'serializes deliveries and accepts only a verifiable consumer receipt' do
    policy
    ack = receipt
    stub_request(:post, destination).with(headers: { 'Idempotency-Key' => row.id, 'Content-Type' => 'application/cloudevents+json' })
                                    .to_return(status: 200, body: ack.to_json, headers: { 'Content-Type' => 'application/json' })
    adapter = transport.new('R03')
    allow(transport).to receive(:new).with('R03').and_return(adapter)
    allow(adapter).to receive(:client).and_return(Net::HTTP.new('workflow.example.test', 443).tap { |client| client.use_ssl = true })
    2.times { deliver }
    expect(row.reload.status).to eq('delivered')
    expect(row.attempts).to eq(1)
    expect(row.payload.fetch('receipt')).to eq(ack['signature'])
    expect(a_request(:post, destination)).to have_been_made.once
  end

  it 'refuses unsigned or foreign acknowledgements' do
    policy
    client = instance_double(transport)
    allow(transport).to receive(:new).with('R03').and_return(client)
    allow(client).to receive(:post).and_return(receipt.merge('tenantid' => 'other'))
    deliver
    expect(row.reload.status).to eq('dead')
    expect(row.payload).not_to have_key('receipt')
  end

  it 'rejects corrupted envelopes without network access' do
    policy
    row.update!(payload_sha256: 'changed')
    deliver
    expect(row.reload.status).to eq('dead')
  end

  it 'defers in degraded mode and retries lease expiry with a bounded attempt budget' do
    policy
    registry = Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
    begin
      registry.set(tenant, true)
      deliver
      expect(row.reload.attempts).to eq(0)
    ensure
      registry.set(tenant, false)
    end
    row.update!(status: 'sending', attempts: 3, updated_at: 2.minutes.ago)
    with_modified_env('CHARTWEBPREM_R03_SIGNING_KEY' => nil) { deliver }
    expect(row.reload).to have_attributes(status: 'pending', attempts: 4)
    deliver
    expect(row.reload.attempts).to eq(4)
    travel 1.minute do
      with_modified_env('CHARTWEBPREM_R03_SIGNING_KEY' => nil) { deliver }
    end
    expect(row.reload).to have_attributes(status: 'dead', attempts: 5)
  end

  it 'protects against endpoint changes after enqueue' do
    policy
    with_modified_env('CHARTWEBPREM_R03_URL' => 'https://other.example.test') do
      expect { receiver.deliver(row) }.to raise_error(transport::Unavailable)
    end
  end
end
