require 'rails_helper'

RSpec.describe KnowledgeChangesChannel do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:member) { account.account_users.find_by!(user: admin) }
  let(:ticket) { Chartwebprem::OperationTicket.issue('R21-F03', member) }

  before { stub_connection }

  it 'only streams changes for the authenticated tenant' do
    subscribe(ticket: ticket, account_id: account.id + 1)
    expect(subscription).to be_confirmed
    expect(subscription).to have_stream_for(described_class.stream_name(account.id))
    expect(subscription).not_to have_stream_for(described_class.stream_name(account.id + 1))
  end

  it 'rejects capabilities issued for another feature' do
    subscribe(ticket: Chartwebprem::OperationTicket.issue('R21-F02', member))
    expect(subscription).to be_rejected
  end

  it 'rejects expired and revoked credentials' do
    original = ticket
    travel 6.minutes do
      subscribe(ticket: original)
      expect(subscription).to be_rejected
    end
    member.update!(role: :agent)
    expect(Chartwebprem::OperationTicket.member('R21-F03', original)).to be_nil
  end
end
