require 'rails_helper'

RSpec.describe Chartwebprem::ReportSnapshot do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:service) { described_class.new(account: account, user: admin) }

  around do |example|
    with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32)) { example.run }
  end

  it 'uses closed UTC days, binds the viewer and refuses expired and altered proofs' do
    create(:conversation, account: account, created_at: 2.days.ago, status: :resolved)
    create(:conversation, account: account, created_at: Time.current)
    create(:conversation, created_at: 2.days.ago)
    snapshot = service.capture(7)
    expect(snapshot[:report]['counts'].values.sum).to eq(1)
    expect(snapshot[:report]['counts']['resolved']).to eq(1)
    expect(service.verify(snapshot[:proof])[:digest]).to eq(snapshot[:digest])
    peer = described_class.new(account: account, user: create(:user, account: account, role: :administrator))
    expect { peer.verify(snapshot[:proof]) }.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
    expect { service.verify("#{snapshot[:proof]}xx") }.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
    travel 11.minutes do
      expect { service.verify(snapshot[:proof]) }.to raise_error(Chartwebprem::RuntimePrimitives::NotFoundError)
    end
  end
end
