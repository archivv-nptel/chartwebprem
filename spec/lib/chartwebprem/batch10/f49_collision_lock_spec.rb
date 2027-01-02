require 'rails_helper'

RSpec.describe Chartwebprem::Batch10::F49CollisionLock do
  let(:ticket) { create(:conversation) }
  let(:owner) { create(:user, account: ticket.account) }
  let(:other) { create(:user, account: ticket.account) }
  let(:first) { Conversations::ReplyLock.new(ticket, owner) }
  let(:second) { Conversations::ReplyLock.new(ticket, other) }

  it 'serializes a ticket lease and permits only the holder to release' do
    expect(first.claim).to be(true)
    expect(second.claim).to be(false)
    expect(second.release).to be(false)
    expect(first.claim).to be(true)
    expect(first.release).to be(true)
    expect(Chartwebprem::CollisionLock.where(tenant_id: ticket.account_id)).to be_empty
  end

  it 'supports release replay without letting a former holder remove the new lease' do
    first.claim
    first.release
    expect(first.release).to be(true)
    expect(second.claim).to be(true)
    expect(first.release).to be(false)
    expect(Chartwebprem::CollisionLock.where(tenant_id: ticket.account_id).count).to eq(1)
  end

  it 'keeps a live lease on cache loss and admits another agent after the 15 second deadline' do
    first.claim
    Redis::Alfred.delete(format(Redis::RedisKeys::CONVERSATION_REPLY_LOCK, account_id: ticket.account_id, conversation_id: ticket.id))
    expect(second.claim).to be(false)
    travel 16.seconds
    expect(second.claim).to be(true)
    expect(first.claim).to be(false)
  end

  it 'records changes once per edit without storing draft contents or accepting a competing revision' do
    2.times { first.claim(draft: 'version one') }
    expect(second.claim(draft: 'blocked')).to be(false)
    first.claim(draft: 'version two')
    rows = Chartwebprem::DraftRevision.where(tenant_id: ticket.account_id, conversation_id: ticket.id).order(:id)
    expect(rows.pluck(:digest)).to eq(['version one', 'version two'].map { |s| Digest::SHA256.hexdigest(s) })
    expect(rows.to_json).not_to include('version one')
    expect { rows.first.destroy! }.to raise_error(ActiveRecord::ReadOnlyRecord)
  end
end
