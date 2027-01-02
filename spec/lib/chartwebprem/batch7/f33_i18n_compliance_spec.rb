# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'I18nCompliance endpoints', type: :request do
  let(:account) { create(:account) }
  let(:payload) { { locale: 'ar', region: 'EU', consent: true, messages: { subject: 'موضوع', thread: 'محادثة' } } }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:headers) { admin.create_new_auth_token.merge('Idempotency-Key' => 'create-1') }
  let(:ticket) { create(:conversation, account: account) }

  around do |example|
    with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32)) { example.run }
  end

  def path(suffix = '', slug = 'i18n-compliance')
    "/api/v2/chartwebprem/#{slug}/bundles#{suffix}?account_id=#{account.id}"
  end

  def register(input = payload)
    post path('', 'full-i18n-rtl-regional-compliance-pack'), params: input.merge(schema_version: 1), headers: headers, as: :json
    response.parsed_body
  end

  def invoke(row, data = {})
    params = { schema_version: 1, expected_version: row.fetch('version'), conversation_id: ticket.display_id }.merge(data)
    post path("/#{row.fetch('id')}/export_thread"), params: params, headers: headers.merge('Idempotency-Key' => 'op-1'), as: :json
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

  it 'renders right to left, masks contacts, and excludes private and expired messages' do
    create(:message, conversation: ticket, account: account, inbox: ticket.inbox, message_type: :incoming,
                     content: 'Call 1234567890 or mail a@example.org')
    create(:message, conversation: ticket, account: account, inbox: ticket.inbox, private: true, content: 'private')
    create(:message, conversation: ticket, account: account, inbox: ticket.inbox, created_at: 32.days.ago, content: 'expired')
    invoke(register)
    expect(response.parsed_body).to include('direction' => 'rtl', 'entries' => ['Call [phone] or mail [email]'])
  end

  it 'rejects unsafe labels and does not export without consent' do
    register(payload.merge(messages: { subject: '<img>', thread: 'ok' }))
    expect(response).to have_http_status(:bad_request)
    invoke(register(payload.merge(consent: false)))
    expect(response).to have_http_status(:not_found)
  end

  it 'rechecks consent before download and never releases another account thread' do
    row = register
    invoke(row, conversation_id: ticket.display_id + 52)
    expect(response).to have_http_status(:not_found)
    invoke(row)
    expect(response.parsed_body).to include('retention_days' => 30, 'locale' => 'ar')
    patch path("/#{row.fetch('id')}"), params: { schema_version: 1, expected_version: 1, consent: false }, headers: headers, as: :json
    revoked = response.parsed_body
    invoke(row)
    expect(response).to have_http_status(:conflict)
    invoke(revoked)
    expect(response).to have_http_status(:not_found)
  end
end
