require 'rails_helper'

RSpec.describe CopilotSidecarRun do
  let(:account) { create(:account) }
  let(:membership) { create(:account_user, account: account) }
  let(:conversation) { create(:conversation, account: account) }
  let(:plan) do
    tasks = { 'summarize' => [], 'reply_suggestion' => ['summarize'] }
    request = { 'version' => 'internal.core.v1', 'conversation_id' => conversation.display_id, 'tasks' => tasks }
    Core::Ts::CopilotSidecarSchema.compile!(request, 'key')
  end
  let(:run) do
    described_class.new(account: account, account_user: membership, conversation: conversation, idempotency_key: 'key', payload_json: plan)
  end

  it 'rejects a foreign membership or conversation even when the display IDs coincide' do
    other = create(:account)
    run.account_user = create(:account_user, account: other)
    run.conversation = create(:conversation, account: other)
    expect(run.conversation.display_id).to eq(conversation.display_id)
    expect(run).not_to be_valid
    expect(run.errors.attribute_names).to include(:account_user, :conversation)
  end

  it 'rejects a duplicate or out-of-order checkpoint without changing the checksum' do
    run.save!
    run.claim!
    expect(run.record_result!('reply_suggestion', 'Out of order')).to be(false)
    run.record_result!('summarize', 'Initial summary')
    expect { run.record_result!('summarize', 'Duplicate') }.not_to change(run, :audit_checksum)
    expect(run.checkpoints.pluck('message').compact).to eq(['Initial summary'])
    expect(run).to be_running
  end
end
