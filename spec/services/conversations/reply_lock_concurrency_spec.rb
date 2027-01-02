require 'rails_helper'

RSpec.describe Conversations::ReplyLock do
  self.use_transactional_tests = false

  let!(:account) { create(:account) }
  let!(:conversation) { create(:conversation, account: account) }
  let!(:agents) { Array.new(2) { create(:user, account: account, role: :administrator) } }

  after do
    perform_enqueued_jobs(only: ActiveRecord::DestroyAssociationAsyncJob) do
      conversation.destroy!
      account.contacts.each(&:destroy!)
      account.destroy!
      agents.each(&:destroy!)
    end
  end

  it 'stores one public message when two tabs retry the same submission' do
    actor = agents.first
    id = conversation.id
    barrier = Concurrent::CyclicBarrier.new(2)
    threads = Array.new(2) do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ticket = Conversation.find(id)
          sender = Conversations::ReplySend.new(ticket, actor, 'echo-dual', { 'content' => 'One reply' })
          raise 'Missing concurrent submission' unless barrier.wait(10)

          sender.perform { Messages::MessageBuilder.new(actor, ticket, { content: 'One reply' }).perform }.id
        end
      end
    end
    expect(threads.map(&:value).uniq).to eq([conversation.messages.sole.id])
    expect(Chartwebprem::ReplySendReceipt.where(account: account).count).to eq(1)
  end

  it 'allows one competing first writer and one durable revision on independent connections' do
    barrier = Concurrent::CyclicBarrier.new(2)
    id = conversation.id
    threads = agents.map do |agent|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ticket = Conversation.find(id)
          raise 'Missing competing agent' unless barrier.wait(10)

          [agent.id, described_class.new(ticket, agent).claim(draft: 'a reply')]
        end
      end
    end
    outcomes = threads.map(&:value)
    expect(outcomes.map(&:last)).to contain_exactly(true, false)
    winner = outcomes.find(&:last).first
    expect(Chartwebprem::CollisionLock.where(tenant_id: account.id).pluck(:lock_holder_id)).to eq([winner.to_s])
    expect(Chartwebprem::DraftRevision.where(tenant_id: account.id).pluck(:actor_id)).to eq([winner])
  end
end
