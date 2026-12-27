require 'rails_helper'

RSpec.describe CopilotSidecarJob do
  let(:account) { create(:account) }
  let(:membership) { create(:account_user, account: account, role: :administrator) }
  let(:conversation) { create(:conversation, account: account) }
  let(:tasks) { { 'summarize' => [], 'reply_suggestion' => ['summarize'] } }
  let(:payload) { { 'version' => 'internal.core.v1', 'conversation_id' => conversation.display_id, 'tasks' => tasks } }
  let(:run) do
    plan = Core::Ts::CopilotSidecarSchema.compile!(payload, 'request-1')
    Core::Ts::CopilotSidecarService.new(account_user: membership, conversation: conversation).submit(key: 'request-1', payload: plan)
  end

  before { account.enable_features!('captain_tasks') }

  it 'performs each task in order only once across duplicate deliveries and stores no prompt' do
    options = { account: account, conversation_display_id: conversation.display_id }
    summary = instance_double(Captain::SummaryService, perform: { message: 'Summary', request_messages: ['private context'] })
    reply = instance_double(Captain::ReplySuggestionService, perform: { message: 'Draft' })
    expect(Captain::SummaryService).to receive(:new).with(**options).once.ordered.and_return(summary)
    expect(Captain::ReplySuggestionService).to receive(:new).with(**options, user: membership.user).once.ordered.and_return(reply)

    2.times { described_class.perform_now(account.id, run.id) }

    expect(run.reload).to be_completed
    expect(run.checkpoints.pluck('audit_checksum').uniq.size).to eq(4)
    expect(run.checkpoints.last['audit_checksum']).to eq(run.audit_checksum)
    expect(run.checkpoints.to_json).not_to include('private context')
    expect(run.verify!).to eq(run)
  end

  it 'skips a mismatched tenant and an already claimed run' do
    expect(Captain::SummaryService).not_to receive(:new)
    described_class.perform_now(account.id + 1, run.id)
    expect(run.reload).to be_queued
    run.claim!
    described_class.perform_now(account.id, run.id)
    expect(run.reload.checkpoints.pluck('status')).to eq(%w[queued running])
  end

  it 'rechecks access before each step and stops when a feature is revoked' do
    summary = instance_double(Captain::SummaryService)
    allow(Captain::SummaryService).to receive(:new).and_return(summary)
    allow(summary).to receive(:perform) do
      account.disable_features!('captain_tasks')
      { message: 'Summary' }
    end
    expect(Captain::ReplySuggestionService).not_to receive(:new)
    described_class.perform_now(account.id, run.id)

    expect(run.reload.checkpoints.last).to include('status' => 'failed', 'code' => 'R21_ACCESS_REVOKED', 'retryable' => false)
    expect(run.checkpoints.pluck('message').compact).to be_empty
  end

  [nil, 'unparsed', [], { message: "secret\0data" }, { message: 'do not store', error_code: 503 }].each_with_index do |invalid, index|
    it "degrades safely on invalid provider response #{index + 1}" do
      summary = instance_double(Captain::SummaryService, perform: invalid)
      allow(Captain::SummaryService).to receive(:new).and_return(summary)
      expect(Captain::ReplySuggestionService).not_to receive(:new)

      2.times { described_class.perform_now(account.id, run.id) }

      expect(run.reload.verify!).to be_degraded
      expect(run.checkpoints.pluck('message').compact).to be_empty
      expect(run.checkpoints.last).to include('action' => 'review_conversation', 'retryable' => true)
    end
  end

  it 'does not run a dependent task or expose provider errors after a failure' do
    summary = instance_double(Captain::SummaryService, perform: { error: 'private diagnostic' })
    allow(Captain::SummaryService).to receive(:new).and_return(summary)
    expect(Captain::ReplySuggestionService).not_to receive(:new)
    described_class.perform_now(account.id, run.id)

    expect(run.reload.checkpoints.last).to include('status' => 'degraded', 'action' => 'review_conversation', 'code' => 'OWN04_PROVIDER_UNAVAILABLE')
    expect(run.checkpoints.to_json).not_to include('private diagnostic')
  end

  it 'preserves completed work when a subsequent request times out' do
    summary = instance_double(Captain::SummaryService, perform: { message: 'Summary' })
    reply = instance_double(Captain::ReplySuggestionService)
    allow(Captain::SummaryService).to receive(:new).and_return(summary)
    allow(Captain::ReplySuggestionService).to receive(:new).and_return(reply)
    allow(reply).to receive(:perform).and_raise(Timeout::Error)
    described_class.perform_now(account.id, run.id)

    expect(run.reload).to be_degraded
    expect(run.checkpoints.pluck('message').compact).to eq(['Summary'])
    expect(run.checkpoints.last).to include('degraded_fallback_used' => true, 'retryable' => true)
  end

  it 'does not treat exhausted Captain credits as a transient error' do
    summary = instance_double(Captain::SummaryService, perform: { error_code: 429, error: 'Limit reached' })
    allow(Captain::SummaryService).to receive(:new).and_return(summary)
    expect(Captain::ReplySuggestionService).not_to receive(:new)
    described_class.perform_now(account.id, run.id)

    expect(run.reload.checkpoints.last).to include('status' => 'failed', 'code' => 'R21_QUOTA_EXCEEDED', 'retryable' => false)
  end

  it 'only expires stalled work and rejects a late result' do
    run.claim!
    travel 16.minutes
    Internal::ExpireCopilotSidecarRunsJob.perform_now
    expect(run.reload).to be_degraded
    expect(run.record_result!('summarize', 'Late')).to be(false)
    expect(run.checkpoints.last).to include('code' => 'R21_WORKER_UNAVAILABLE')
    travel 1.day
    expect { Internal::ExpireCopilotSidecarRunsJob.perform_now }.to change(CopilotSidecarRun, :count).by(-1)
  end

  it 'does not let a damaged checkpoint prevent recovery of other runs' do
    run.update!(audit_checksum: 'damaged')
    plan = Core::Ts::CopilotSidecarSchema.compile!(payload, 'request-2')
    other = Core::Ts::CopilotSidecarService.new(account_user: membership, conversation: conversation).submit(key: 'request-2', payload: plan)
    travel 16.minutes

    Internal::ExpireCopilotSidecarRunsJob.perform_now
    expect(other.reload).to be_degraded
    expect { run.reload.verify! }.to raise_error(CopilotSidecarRun::InvalidChecksum)
  end

  it 'removes results when the conversation is deleted and ignores queued work for it' do
    id = run.id
    expect { conversation.destroy! }.to change(CopilotSidecarRun, :count).by(-1)
    expect(Captain::SummaryService).not_to receive(:new)
    described_class.perform_now(account.id, id)
  end

  it 'removes results when the requesting agent leaves the account' do
    run
    expect { membership.destroy! }.to change(CopilotSidecarRun, :count).by(-1)
  end
end
