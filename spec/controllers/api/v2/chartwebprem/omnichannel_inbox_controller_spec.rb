require 'rails_helper'

RSpec.describe 'Omnichannel Inbox operations', type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:headers) { admin.create_new_auth_token.merge('Idempotency-Key' => 'create-001') }
  let(:valid) { { channel: 'email', body: 'welcome', expected_sha256: Digest::SHA256.hexdigest('welcome') }.merge(schema_version: 1) }
  let(:changed) { { body: 'edited', expected_sha256: Digest::SHA256.hexdigest('edited') } }

  around { |example| with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32)) { example.run } }

  def endpoint(path = '', slug = 'omnichannel', tenant = account)
    "/api/v2/chartwebprem/#{slug}/messages#{path}?account_id=#{tenant.id}"
  end

  def submit
    post endpoint, params: valid, headers: headers, as: :json
    expect(response).to have_http_status(:created)
    expect(response.headers['Cache-Control']).to include('no-store')
    response.parsed_body.fetch('id')
  end

  it 'persists exactly one operation across retries on both routes and refuses changed input' do
    id = submit
    post endpoint('', 'omnichannel-unified-inbox-web-wa-email'), params: valid, headers: headers, as: :json
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include('id' => id, 'replayed' => true)
    post endpoint, params: valid.merge(changed), headers: headers, as: :json
    expect(response).to have_http_status(:conflict)
    get endpoint, headers: headers
    expect(response.parsed_body.fetch('messages').pluck('id')).to eq([id])
  end

  it 'checks optimistic versions on update and deletion and preserves the tombstone' do
    path = "/#{submit}"
    patch endpoint(path), params: changed.merge(schema_version: 1, expected_version: 1), headers: headers, as: :json
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body['version']).to eq(2)
    patch endpoint(path), params: changed.merge(schema_version: 1, expected_version: 1), headers: headers, as: :json
    expect(response).to have_http_status(:conflict)
    delete endpoint(path), params: { schema_version: 1, expected_version: 1 }, headers: headers, as: :json
    expect(response).to have_http_status(:conflict)
    delete endpoint(path), params: { schema_version: 1, expected_version: 2 }, headers: headers, as: :json
    expect(response).to have_http_status(:no_content)
    post endpoint, params: valid, headers: headers, as: :json
    expect(response).to have_http_status(:conflict)
  end

  it 'rejects invalid schemas, untrusted attributes, missing keys and spoofed identity' do
    [valid.merge(schema_version: 2), valid.merge(actor_id: 3), { schema_version: 1 }].each do |invalid|
      post endpoint, params: invalid, headers: headers, as: :json
      expect(response).to have_http_status(:bad_request)
    end
    post endpoint, params: valid, headers: headers.except('Idempotency-Key'), as: :json
    expect(response).to have_http_status(:bad_request)
    get endpoint, headers: headers.merge('X-Tenant-Id' => '999999')
    expect(response).to have_http_status(:forbidden)
    agent = create(:user, account: account, role: :agent)
    get endpoint, headers: agent.create_new_auth_token
    expect(response).to have_http_status(:forbidden)
  end

  it 'isolates records and resumes the audit event stream without private inputs' do
    id = submit
    other = create(:account)
    user = create(:user, account: other, role: :administrator)
    get endpoint("/#{id}", 'omnichannel', other), headers: user.create_new_auth_token
    expect(response).to have_http_status(:not_found)
    get endpoint('/stream'), headers: headers
    expect(response.media_type).to eq('text/event-stream')
    expect(response.body).to include(id, 'operation.progress', 'checksum')
    expect(response.body).not_to include('welcome', 'Reset password', 'Priority')
    get endpoint('/stream'), headers: headers.merge('Last-Event-ID' => '1')
    expect(response.body).not_to include(id)
  end

  it 'verifies the raw UTF-8 payload and does not persist tampered inputs' do
    body = 'কেমন আছো'
    post endpoint, params: valid.merge(body: body), headers: headers, as: :json
    expect(response).to have_http_status(:bad_request)
    post endpoint, params: valid.merge(body: body, expected_sha256: Digest::SHA256.hexdigest(body)), headers: headers, as: :json
    expect(response).to have_http_status(:created)
    expect(response.parsed_body.dig('payload', 'byte_size')).to eq(body.bytesize)
  end

  describe 'canonical inbox' do
    let(:ticket) { create(:conversation, account: account).reload }
    let(:incoming) { create(:message, account: account, conversation: ticket, inbox: ticket.inbox, content: 'Please help') }
    let(:handoff) { { schema_version: 1, message_id: incoming.id, checksum: Digest::SHA256.hexdigest(incoming.content) } }

    it 'exposes current text only for public messages from this account and deduplicates a private review' do
      create(:message, account: account, conversation: ticket, inbox: ticket.inbox, private: true)
      attrs = handoff
      get endpoint, headers: headers
      expect(response.parsed_body['incoming'].pluck('id')).to eq([incoming.id])
      2.times { post endpoint('/handoff'), params: attrs, headers: headers, as: :json }
      expect(response.parsed_body['replayed']).to be(true)
      expect(ticket.messages.outgoing.pluck(:private)).to eq([true])
      get endpoint, headers: headers
      expect(response.parsed_body['messages']).to be_empty
    end

    it 'refuses edits between display and handoff and rejects an unrelated account' do
      attrs = handoff
      incoming.update!(content: 'Updated')
      post endpoint('/handoff'), params: attrs, headers: headers, as: :json
      expect(response).to have_http_status(:conflict)
      post endpoint('/handoff'), params: attrs.merge(message_id: create(:message).id), headers: headers, as: :json
      expect(response).to have_http_status(:not_found)
      expect(ticket.messages.outgoing).to be_empty
    end
  end
end
