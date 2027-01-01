# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Chartwebprem::Batch6::F29VoiceTts do
  subject(:service) { Chartwebprem::CompositionRoot.build_voice(repo: repo, account: account, user: admin) }

  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:secret) { SecureRandom.hex(32) }
  let(:scope) { { tenant_id: account.id, feature_id: described_class::FEATURE_ID } }
  let(:repo) do
    Chartwebprem::Persistence::DomainRepository.new(account: account, user: admin, feature: described_class::FEATURE_ID, signing_secret: secret)
  end

  around do |example|
    with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => secret) { example.run }
  end

  it 'records one billable creation and no extra charge for a replay' do
    first = service.create('Welcome', 'en-US', 'receipt-a')
    replay = service.create('Welcome', 'en-US', 'receipt-a')
    expect(replay).to include(id: first[:id], replayed: true)
    expect(repo.total_usage(**scope)).to eq(1)
    expect(service.list.pluck(:text)).to eq(['Welcome'])
  end

  it 'rolls back state, usage and the delivery receipt in one transaction' do
    service.list
    Account.transaction(requires_new: true) do
      service.create('Rollback', 'en-US', 'receipt-b')
      raise ActiveRecord::Rollback
    end
    expect(service.list).to be_empty
    expect(repo.total_usage(**scope)).to eq(0)
    expect(service.create('Retry', 'en-US', 'receipt-b')).to include(replayed: false)
  end

  it 'keeps sessions private even when two operators use the same key' do
    service.create('Private', 'en-US', 'receipt-c')
    other = create(:user, account: account, role: :administrator)
    store = Chartwebprem::Persistence::DomainRepository.new(account: account, user: other, feature: described_class::FEATURE_ID,
                                                            signing_secret: secret)
    peer = Chartwebprem::CompositionRoot.build_voice(repo: store, account: account, user: other)
    expect(peer.list).to be_empty
    expect { peer.create('Private', 'en-US', 'receipt-c') }.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)
  end
end
