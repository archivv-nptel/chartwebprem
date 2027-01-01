require 'rails_helper'

RSpec.describe Chartwebprem::Batch4::F19OnboardingImporter do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:inbox) { create(:inbox, account: account, channel: create(:channel_widget, account: account)) }
  let(:service) { Chartwebprem::CompositionRoot.build_onboarding(account: account, user: admin) }
  let(:data) do
    { 'inbox_id' => inbox.id, 'template_key' => 'saas_support', 'format' => 'csv', 'content' => "email,name,external_id\na@example.org,A,01" }
  end
  let(:errors) { Chartwebprem::RuntimePrimitives }

  around { |example| with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32)) { example.run } }

  it 'parses mapped CSV with quoted fields, BOM, case-folded duplicates and invalid rows without revealing PII' do
    mapping = { 'email' => 'buyer_email', 'name' => 'buyer', 'external_id' => 'number' }
    csv = "\uFEFFbuyer_email,buyer,number\na@example.org,\"Last, First\",a\nA@example.org,A,a2\na,b,c\nb@example.org,B,a"
    report = service.dry_run(data.merge('mapping' => mapping, 'content' => csv))
    expect(report).to include('valid_count' => 1, 'duplicate_count' => 2)
    expect(report['errors'].pluck('row')).to eq([2, 3, 4])
    expect(report.to_json).not_to include('example.org')
    expect(account.contacts).to be_empty
  end

  it 'rejects cyclic dependencies, malformed inputs, unsupported inboxes and oversized sources' do
    variants = [{ 'custom_graph' => { 'nodes' => %w[a b], 'edges' => [%w[a b], %w[b a]] } }, { 'format' => 'json' },
                { 'content' => 'x' * 131_073 }, { 'template_key' => 'other' }, { 'sample' => true }, { 'mapping' => {} },
                { 'content' => "name,name,email\nb,a,c" }, { 'content' => "name,email,external_id\n#{("A,a@b.com,1\n" * 251)}" }]
    variants.each { |change| expect { service.dry_run(data.merge(change)) }.to raise_error(errors::ValidationError) }
    expect { service.dry_run(data.merge('inbox_id' => create(:inbox).id)) }.to raise_error(errors::NotFoundError)
  end

  it 'returns a static preview and denies mutations while degraded' do
    registry = Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
    registry.set(account.id, true)
    expect(service.list[:templates].keys).to eq(['saas_support'])
    expect(service.dry_run(data)['valid_count']).to eq(1)
    expect { service.create(data, 'import') }.to raise_error(errors::CircuitOpenError)
  ensure
    registry.set(account.id, false)
  end

  it 'rolls back a chunk on conflict and retains a retryable checkpoint' do
    existing = create(:contact, account: account, email: 'occupied@example.org')
    data['content'] += "\noccupied@example.org,B,02"
    id = service.create(data, 'new').dig(:record, :id)
    service.transition(id, 1, 'start')
    service.process_chunk(id, 2)
    expect(service.get(id)[:payload]).to include('stage' => 'interrupted', 'cursor' => 0)
    expect(account.contacts.reload).to contain_exactly(existing)
    expect(inbox.contact_inboxes).to be_empty
  end

  it 'preserves unrelated contacts and refuses to remove a modified sample' do
    id = service.create(data.except('format', 'content').merge('sample' => true), 'demo').dig(:record, :id)
    service.transition(id, 1, 'start')
    service.process_chunk(id, 2)
    account.contacts.last.update!(name: 'Real user')
    expect { service.discard(id, 3) }.to raise_error(errors::ConflictError)
    expect(account.contacts.count).to eq(2)
  end
end
