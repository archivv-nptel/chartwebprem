# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'PluginRuntime endpoints', type: :request do
  let(:account) { create(:account) }
  let(:payload) { { slug: 'triage', origin: 'https://widget.example.test' } }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:headers) { admin.create_new_auth_token.merge('Idempotency-Key' => 'create-1') }
  let(:ticket) { create(:conversation, account: account) }

  around do |example|
    with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32), 'CHARTWEBPREM_PLUGIN_ORIGINS' => 'https://widget.example.test') { example.run }
  end

  def path(suffix = '', slug = 'plugin-runtime')
    "/api/v2/chartwebprem/#{slug}/extensions#{suffix}?account_id=#{account.id}"
  end

  def register(input = payload)
    post path('', 'sandboxed-plugin-marketplace-hook-runtime'), params: input.merge(schema_version: 1), headers: headers, as: :json
    response.parsed_body
  end

  def invoke(row, data = {})
    params = { schema_version: 1, expected_version: row.fetch('version'), conversation_id: ticket.display_id }.merge(data)
    post path("/#{row.fetch('id')}/read"), params: params, headers: headers.merge('Idempotency-Key' => 'op-1'), as: :json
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

  it 'limits access to approved manifest fields' do
    register(payload.merge(capabilities: %w[read_tickets write_notes]))
    expect(response).to have_http_status(:bad_request)
    row = register
    invoke(row)
    expect(response.parsed_body.fetch('conversation').keys).to match_array(%w[display_id status])
    expect(response.parsed_body.fetch('manifest')).to eq(row.fetch('manifest'))
  end

  it 'disables a running widget when its approved origin is withdrawn' do
    row = register
    with_modified_env('CHARTWEBPREM_PLUGIN_ORIGINS' => '') { invoke(row) }
    expect(response).to have_http_status(:not_found)
  end

  it 'denies the running widget after revocation and never releases message content' do
    row = register(payload.merge(capabilities: %w[read_tickets read_priority]))
    invoke(row)
    expect(response.parsed_body.fetch('conversation').keys).to match_array(%w[display_id status priority])
    patch path("/#{row.fetch('id')}"), params: { schema_version: 1, expected_version: 1, enabled: false }, headers: headers, as: :json
    changed = response.parsed_body
    invoke(row)
    expect(response).to have_http_status(:conflict)
    invoke(changed)
    expect(response).to have_http_status(:not_found)
  end

  it 'blocks an unapproved origin and cross-account reads' do
    register(payload.merge(origin: 'https://widget.example.test.evil.test'))
    expect(response).to have_http_status(:bad_request)
    invoke(register, conversation_id: ticket.display_id + 7)
    expect(response).to have_http_status(:not_found)
  end
end
