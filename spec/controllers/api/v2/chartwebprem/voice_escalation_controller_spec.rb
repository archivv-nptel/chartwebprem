require 'rails_helper'

RSpec.describe 'Voice consent and provider delivery', type: :request do
  let(:account) { create(:account) }
  let(:host) { create(:user, account: account, role: :administrator) }
  let(:machine) { create(:user, account: account, role: :administrator) }
  let(:widget) { create(:channel_widget, account: account) }
  let(:inbox) { widget.inbox }
  let(:contact) { create(:contact, account: account) }
  let(:link) { create(:contact_inbox, contact: contact, inbox: inbox, hmac_verified: true) }
  let(:conversation) { create(:conversation, account: account, contact: contact, inbox: inbox, contact_inbox: link) }
  let(:headers) { host.create_new_auth_token.merge('Idempotency-Key' => 'start-1') }
  let(:publisher) { machine.create_new_auth_token.merge('Idempotency-Key' => 'roster-1') }
  let(:request_body) { { schema_version: 1, conversation_id: conversation.display_id, mode: 'voice_and_screen' } }
  let(:consent) { { schema_version: 1, mode: 'voice_and_screen', expected_version: 1, event: 'accept' } }

  around do |example|
    with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32), 'CHARTWEBPREM_R27_ORIGIN' => 'https://calls.example.test',
                      'CHARTWEBPREM_R22_PUBLISHER_ID' => machine.id.to_s, 'CHARTWEBPREM_R27_PROVIDER_ID' => machine.id.to_s) { example.run }
  end

  before do
    inbox.add_members([host.id])
    host.account_users.first.update!(auto_offline: false, availability: 'online')
    OnlineStatusTracker.set_status(account.id, host.id, 'online')
    roster
  end

  def roster(ids = [host.id], key = publisher)
    data = { schema_version: 1, inbox_id: inbox.id, observed_at: Time.current.to_i, eligible: ids }
    post api('/roster'), params: data, headers: key, as: :json
  end

  def api(path = '', slug = 'voice-escalation')
    "/api/v2/chartwebprem/#{slug}/sessions#{path}?account_id=#{account.id}"
  end

  def widget_url(path = '')
    "/api/v1/widget/voice_sessions#{path}?website_token=#{widget.website_token}"
  end

  def visitor(identity = link)
    token = Widget::TokenService.new(payload: { source_id: identity.source_id, inbox_id: inbox.id }).generate_token
    { 'X-Auth-Token' => token }
  end

  def invite
    post api, params: request_body, headers: headers, as: :json
    expect(response).to have_http_status(:created)
    expect(response.parsed_body.fetch('phase')).to eq('awaiting_consent')
    response.parsed_body.fetch('id')
  end

  def respond(id, attrs = {}, identity = link)
    post widget_url("/#{id}/respond_to_invitation"), params: consent.merge(attrs), headers: visitor(identity), as: :json
  end

  def callback(id, auth = publisher)
    data = { schema_version: 1, expected_version: 2, event: 'connected', room: 'r27-room' }
    post api("/#{id}/callback"), params: data, headers: auth, as: :json
  end

  def connect
    id = invite
    respond(id)
    expect(response.parsed_body['phase']).to eq('authorized')
    callback(id)
    expect(response.parsed_body['phase']).to eq('ready')
    id
  end

  it 'gates a real participant on explicit consent and the provider confirmation' do
    id = invite
    callback(id)
    expect(response).to have_http_status(:conflict)
    get widget_url, headers: visitor
    expect(response.parsed_body).to include('id' => id, 'phase' => 'awaiting_consent')
    respond(id)
    expect(response.parsed_body['phase']).to eq('authorized')
    get api, headers: publisher
    expect(response.parsed_body.fetch('sessions').pluck('id')).to eq([id])
    callback(id, headers)
    expect(response).to have_http_status(:forbidden)
    callback(id)
    expect(response.parsed_body.fetch('phase')).to eq('ready')
    callback(id)
    expect(response.parsed_body.fetch('version')).to eq(3)
  end

  it 'exchanges visitor admission once and revokes host credentials on stop' do
    id = connect
    post widget_url("/#{id}/join"), params: { schema_version: 1 }, headers: visitor, as: :json
    token = CGI.unescape(URI.parse(response.parsed_body.fetch('url')).fragment)
    payload = { schema_version: 1, token: token }
    post api('/exchange'), params: payload, headers: publisher, as: :json
    expect(response.parsed_body).to include('role' => 'visitor', 'room' => 'r27-room')
    post api('/exchange'), params: payload, headers: publisher, as: :json
    expect(response).to have_http_status(:conflict)
    post api("/#{id}/join"), params: { schema_version: 1 }, headers: headers, as: :json
    payload[:token] = CGI.unescape(URI.parse(response.parsed_body.fetch('url')).fragment)
    respond(id, event: 'stop', expected_version: 3)
    expect(response.parsed_body['phase']).to eq('ended')
    post api('/exchange'), params: payload, headers: publisher, as: :json
    expect(response).to have_http_status(:forbidden)
  end

  it 'prevents customer substitution, unverified identities, scope changes and stale grants' do
    id = invite
    other = create(:contact_inbox, contact: create(:contact, account: account), inbox: inbox, hmac_verified: true)
    respond(id, {}, other)
    expect(response).to have_http_status(:not_found)
    respond(id, mode: 'voice')
    expect(response).to have_http_status(:conflict)
    link.update!(hmac_verified: false)
    respond(id)
    expect(response).to have_http_status(:forbidden)
    link.update!(hmac_verified: true)
    travel_to(6.minutes.from_now) do
      roster([host.id], publisher.merge('Idempotency-Key' => 'refresh'))
      respond(id)
      expect(response).to have_http_status(:conflict)
      get api("/#{id}"), headers: headers
      expect(response.parsed_body['phase']).to eq('expired')
    end
  end

  it 'deduplicates across aliases, rejects client rankings and prevents a second invitation' do
    id = invite
    post api('', 'r27-live-voice-screen-share-escalation'), params: request_body, headers: headers, as: :json
    expect(response.parsed_body).to include('id' => id, 'replayed' => true)
    post api, params: request_body.merge(candidates: []), headers: headers, as: :json
    expect(response).to have_http_status(:bad_request)
    post api, params: request_body.merge(mode: 'voice'), headers: headers, as: :json
    expect(response).to have_http_status(:conflict)
    post api, params: request_body, headers: headers.merge('Idempotency-Key' => 'second'), as: :json
    expect(response).to have_http_status(:conflict)
    get api("/#{id}"), headers: machine.create_new_auth_token
    expect(response).to have_http_status(:not_found)
  end

  it 'refuses forged roster changes and fails closed on permission and ticket revocation' do
    id = invite
    roster([], headers)
    expect(response).to have_http_status(:forbidden)
    respond(id, event: 'decline')
    expect(response.parsed_body['phase']).to eq('declined')
    callback(id)
    expect(response).to have_http_status(:conflict)
    travel_to(10.seconds.from_now) do
      roster([], publisher.merge('Idempotency-Key' => 'revoke'))
      get api("/#{id}"), headers: headers
      expect(response).to have_http_status(:forbidden)
    end
    conversation.update!(status: :resolved)
    get api("/#{id}"), headers: headers
    expect(response).to have_http_status(:not_found)
  end

  it 'scopes provider pagination and removes sessions after the visitor withdraws consent' do
    id = connect
    get api('/page/invalid'), headers: publisher
    expect(response).to have_http_status(:bad_request)
    get api, headers: headers
    expect(response).to have_http_status(:forbidden)
    get api("/conversations/#{conversation.display_id}"), headers: headers
    expect(response.parsed_body).to include('id' => id, 'phase' => 'ready')
    respond(id, event: 'stop', expected_version: 3)
    get api, headers: publisher
    expect(response.parsed_body).to eq('sessions' => [], 'next_cursor' => nil)
  end

  it 'denies offline hosts even with a fresh roster' do
    OnlineStatusTracker.set_status(account.id, host.id, 'offline')
    post api, params: request_body, headers: headers, as: :json
    expect(response).to have_http_status(:forbidden)
  end
end
