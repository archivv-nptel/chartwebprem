require 'rails_helper'

RSpec.describe Conversations::ReplyLock do
  let(:conversation) { create(:conversation) }
  let(:agent) { build_stubbed(:user) }
  let(:teammate) { build_stubbed(:user) }
  let(:lock) { described_class.new(conversation, agent) }
  let(:contender) { described_class.new(conversation, teammate) }

  it 'expires 15 seconds after the last successful claim, even if another agent is waiting' do
    freeze_time do
      expect(lock.claim).to be(true)
      travel 10.seconds
      expect(lock.claim).to be(true)
      travel 14.seconds
      expect(contender.claim).to be(false)
      travel 2.seconds
      expect(contender.claim).to be(true)
      expect(lock.claim).to be(false)
    end
  end

  it 'keeps unrelated conversations independent' do
    other = create(:conversation, account: conversation.account)
    expect(lock.claim).to be(true)
    expect(described_class.new(other, teammate).claim).to be(true)
  end
end
