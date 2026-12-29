require 'rails_helper'

RSpec.describe Chartwebprem::Persistence::DomainRepository do
  let(:account) { create(:account) }
  let(:user) { create(:user, account: account, role: :administrator) }
  let(:scope) { { tenant_id: account.id, feature_id: 'R21-F20' } }
  let(:repo) { described_class.new(account: account, user: user, feature: scope[:feature_id], signing_secret: SecureRandom.hex(32)) }
  let(:errors) { Chartwebprem::RuntimePrimitives }
  let(:attributes) do
    { actor_id: user.id, entity_key: 'plan', idempotency_key: 'settings-v1', payload: { 'request_digest' => 'v1', 'policy' => 'review' } }
  end

  it 'scopes configuration retries to the original actor, feature and request' do
    row = repo.create_state(**scope, **attributes)
    expect(repo.replay_for('settings-v1', 'v1')).to include(id: row[:id], replayed: true)
    expect { repo.replay_for('settings-v1', 'v2') }.to raise_error(errors::ConflictError)
    expect(repo.list_states(**scope, limit: 5, filter: { policy: 'review' }).sole[:id]).to eq(row[:id])
    expect(repo.list_states(**scope, feature_id: 'R21-F21', limit: 5)).to be_empty
    expect { repo.check_actor!(account.id, user.id + 1) }.to raise_error(errors::NotFoundError)
    expect { repo.list_states(**scope, limit: 0) }.to raise_error(errors::ValidationError)
    expect(repo.total_usage(**scope)).to eq(1)
  end

  it 'checks versions and keeps the audit trail after deletion without replaying a deleted record' do
    id = repo.create_state(**scope, **attributes).fetch(:id)
    data = { id: id, payload: { 'policy' => 'manual' }, expected_version: 1 }
    expect(repo.update_state(**scope, **data)).to include(version: 2)
    expect { repo.update_state(**scope, **data) }.to raise_error(errors::ConflictError)
    expect(repo.find_state(**scope, id: id)[:payload]).to eq('policy' => 'manual')
    expect(repo.delete_state(**scope, id: id, expected_version: 2)).to be(true)
    expect { repo.find_state(**scope, id: id) }.to raise_error(errors::NotFoundError)
    expect { repo.replay_for('settings-v1', 'v1') }.to raise_error(errors::ConflictError)
    expect(repo.changes_after(0).map(&:action)).to eq(%w[create update delete])
  end
end
