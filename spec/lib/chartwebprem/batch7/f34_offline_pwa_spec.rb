# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'OfflinePwa endpoints', type: :request do
  let(:account) { create(:account) }
  let(:payload) { { device_id: 'browser-123456789' } }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:headers) { admin.create_new_auth_token.merge('Idempotency-Key' => 'create-1') }
  let(:ticket) { create(:conversation, account: account) }

  around do |example|
    with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32)) { example.run }
  end

  def path(suffix = '', slug = 'offline-pwa')
    "/api/v2/chartwebprem/#{slug}/devices#{suffix}?account_id=#{account.id}"
  end

  def register(input = payload)
    post path('', 'offline-first-responsive-pwa-push-alerts'), params: input.merge(schema_version: 1), headers: headers, as: :json
    response.parsed_body
  end

  def invoke(row, data = {})
    params = { schema_version: 1, expected_version: row.fetch('version'), conversation_id: ticket.display_id }.merge(data)
    post path("/#{row.fetch('id')}/deliver"), params: params, headers: headers.merge('Idempotency-Key' => 'op-1'), as: :json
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

  it 'delivers once across a retry and rejects a changed request' do
    row = register
    body = { text: 'Offline reply', last_message_id: ticket.messages.maximum(:id) || 0 }
    expect { invoke(row, body) }.to change { ticket.messages.count }.by(1)
    expect(response.parsed_body.fetch('replayed')).to be(false)
    expect { invoke(row, body) }.not_to(change { ticket.messages.count })
    expect(response.parsed_body.fetch('replayed')).to be(true)
    invoke(row, body.merge(text: 'Another reply'))
    expect(response).to have_http_status(:conflict)
  end

  it 'does not send across a thread conflict' do
    row = register
    expect { invoke(row, text: 'changed', last_message_id: 9_999_999) }.not_to(change { ticket.messages.count })
    expect(response).to have_http_status(:conflict)
  end

  it 'recovers a device key for only its owner and omits stored receipts' do
    row = register
    expect(row.fetch('queue_key')).to match(/\A[a-f0-9]{64}\z/)
    get path, headers: headers
    device = response.parsed_body.fetch('items').first
    expect(device.fetch('queue_key')).to eq(row.fetch('queue_key'))
    expect(device).not_to have_key('receipts')
    get path, headers: create(:user, account: account, role: :administrator).create_new_auth_token
    expect(response.parsed_body.fetch('items')).to be_empty
  end
end
