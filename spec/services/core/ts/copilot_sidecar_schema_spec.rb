require 'rails_helper'

RSpec.describe Core::Ts::CopilotSidecarSchema do
  let(:input) { { 'conversation_id' => 15, 'version' => 'internal.core.v1', 'tasks' => { 'summarize' => [] } } }

  it 'orders independent tasks consistently and honors explicit dependencies' do
    independent = { 'reply_suggestion' => [], 'summarize' => [] }
    steps = described_class.compile!(input.merge('tasks' => independent), 'key').fetch('steps')
    expect(steps).to eq([['summarize', []], ['reply_suggestion', []]])

    dependent = independent.merge('summarize' => ['reply_suggestion'])
    steps = described_class.compile!(input.merge('tasks' => dependent), 'key').fetch('steps')
    expect(steps).to eq([['reply_suggestion', []], ['summarize', ['reply_suggestion']]])
  end

  it 'validates the key and strict versioned input types' do
    [nil, '', 'a b', "x\n", 'x' * 129].each do |key|
      expect { described_class.compile!(input, key) }.to raise_error(described_class::InvalidRequest)
    end
    [0, -1, '2', 2.0, 2**31, nil, []].each do |id|
      expect { described_class.compile!(input.merge('conversation_id' => id), 'key') }.to raise_error(described_class::InvalidRequest)
    end
    expect { described_class.compile!(input.merge('tenant_id' => 7), 'key') }.to raise_error(described_class::InvalidRequest)
  end

  it 'rejects invalid, cyclic or oversized task graphs' do
    invalid = [
      nil, [], {}, { 'unknown' => [] }, { 'summarize' => 'reply_suggestion' }, { 'summarize' => ['reply_suggestion'] },
      { 'summarize' => ['summarize'], 'reply_suggestion' => [] },
      { 'summarize' => ['reply_suggestion'], 'reply_suggestion' => ['summarize'] },
      { 'summarize' => [], 'reply_suggestion' => ['summarize'] * 100 },
      { 'summarize' => [], 'reply_suggestion' => [], 'other' => [] }
    ]

    invalid.each do |tasks|
      expect { described_class.compile!(input.merge('tasks' => tasks), 'key') }.to raise_error(described_class::InvalidRequest)
    end
  end
end
