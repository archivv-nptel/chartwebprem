# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'AutonomousAgent endpoints', type: :request do
  let(:account) { create(:account) }
  let(:payload) { { goal: 'handoff', conversation_id: ticket.display_id } }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:headers) { admin.create_new_auth_token.merge('Idempotency-Key' => 'create-1') }
  let(:ticket) { create(:conversation, account: account) }

  around do |example|
    with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32), 'CHARTWEBPREM_AGENT_TOOLS' => 'inspect,private_note') { example.run }
  end

  def path(suffix = '', slug = 'autonomous-agent')
    "/api/v2/chartwebprem/#{slug}/runs#{suffix}?account_id=#{account.id}"
  end

  def register(input = payload)
    post path('', 'self-optimizing-autonomous-domain-agent-v2'), params: input.merge(schema_version: 1), headers: headers, as: :json
    response.parsed_body if response.body.present?
  end

  def advance(row, operation)
    params = { schema_version: 1, expected_version: row.fetch('version'), operation: operation }
    patch path("/#{row.fetch('id')}"), params: params, headers: headers, as: :json
    response.parsed_body if response.body.present?
  end

  it 'shares both aliases, replays a matching request and rejects forged attributes' do
    row = register
    expect(response).to have_http_status(:created)
    expect(register).to include('id' => row.fetch('id'), 'replayed' => true)
    get path, headers: headers
    expect(response.parsed_body.fetch('items').size).to eq(1)
    expect(response.headers['Cache-Control']).to include('no-store')
    register(payload.merge(owner: 'forged'))
    expect(response).to have_http_status(:bad_request)
  end

  it 'checks the owner before a write and rejects stale deletion' do
    row = register
    other = create(:user, account: account, role: :administrator)
    target = path("/#{row.fetch('id')}")
    params = { schema_version: 1, expected_version: 1 }
    delete target, headers: other.create_new_auth_token, params: params, as: :json
    expect(response).to have_http_status(:not_found)
    delete target, headers: headers, params: params.merge(expected_version: 8), as: :json
    expect(response).to have_http_status(:conflict)
    delete target, headers: headers, params: params, as: :json
    expect(response).to have_http_status(:no_content)
  end

  it 'never executes a step until the plan is approved' do
    row = register
    advance(row, 'step')
    expect(response).to have_http_status(:conflict)
  end

  it 'pauses when a tool is revoked and resumes without double delivery' do
    approved = advance(register, 'approve')
    checkpoint = advance(approved, 'step')
    expect(checkpoint).to include('cursor' => 1, 'confirmed_units' => 0)
    with_modified_env('CHARTWEBPREM_AGENT_TOOLS' => 'inspect') do
      expect { advance(checkpoint, 'step') }.not_to(change { ticket.messages.count })
      expect(response).to have_http_status(:service_unavailable)
    end
    done = advance(checkpoint, 'step')
    expect(done).to include('stage' => 'completed', 'confirmed_units' => 1)
    expect(ticket.messages.find(done.fetch('note_id'))).to be_private
    expect { advance(checkpoint, 'step') }.not_to(change { ticket.messages.count })
    expect(response).to have_http_status(:conflict)
  end

  it 'refuses custom plans, unrelated tickets and stale observations' do
    register(payload.merge(goal: 'arbitrary'))
    expect(response).to have_http_status(:bad_request)
    register(payload.merge(conversation_id: ticket.display_id + 9))
    expect(response).to have_http_status(:not_found)
    checkpoint = advance(advance(register, 'approve'), 'step')
    create(:message, account: account, conversation: ticket, inbox: ticket.inbox, message_type: :incoming)
    advance(checkpoint, 'step')
    expect(response).to have_http_status(:conflict)
  end
end
