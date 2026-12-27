require 'rails_helper'

RSpec.describe Chartwebprem::Batch1::F01CopilotSidecar do
  let(:account) { create(:account) }
  let(:conversation) { create(:conversation, account: account) }
  let(:membership) { create(:account_user, account: account) }
  let(:input) { { 'version' => 'internal.core.v1', 'conversation_id' => conversation.display_id, 'tasks' => { 'summarize' => [] } } }
  let(:payload) { Core::Ts::CopilotSidecarSchema.compile!(input, 'one') }

  it 'refuses tenant or conversation substitutions before creating any run' do
    wrong = described_class.new(create(:account_user), conversation)
    expect { wrong.submit(key: 'one', payload: payload) }.to raise_error(Pundit::NotAuthorizedError)
    request = described_class.new(membership, conversation)
    expect { request.submit(key: 'one', payload: payload.merge('conversation_id' => -1)) }.to raise_error(Pundit::NotAuthorizedError)
    expect(CopilotSidecarRun.where(tenant_id: account.id)).to be_empty
  end

  it 'uses one receipt and one asynchronous execution for a retried compiled graph' do
    request = described_class.new(membership, conversation)
    expect { 2.times { request.submit(key: 'one', payload: payload) } }.to have_enqueued_job(CopilotSidecarJob).once
    expect(CopilotSidecarRun.where(tenant_id: account.id).sole.verify!).to be_queued
  end
end
