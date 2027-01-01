# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Voice session API', type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:headers) { admin.create_new_auth_token.merge('Idempotency-Key' => 'voice-1') }
  let(:input) { { schema_version: 1, utterance: 'Read this once', locale: 'en-US' } }
  let(:endpoint) { 'https://r10.example.test/intents' }
  let(:audio) { Base64.strict_encode64('OggS---OpusHead---') }

  around do |example|
    with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32),
                      'CHARTWEBPREM_VOICE_ENABLED' => 'true', 'CHARTWEBPREM_R10_URL' => endpoint,
                      'CHARTWEBPREM_R02_URL' => '', "CHARTWEBPREM_R10_TOKEN_#{account.id}" => SecureRandom.hex(32)) { example.run }
  end

  def path(suffix = '', slug = 'voice-tts', tenant = account)
    "/api/v2/chartwebprem/#{slug}/sessions#{suffix}?account_id=#{tenant.id}"
  end

  def create_voice_session
    post path('', 'r02-multilingual-tts-r10-voice-command-mode'), headers: headers, params: input, as: :json
    expect(response).to have_http_status(:created)
    response.parsed_body.fetch('id')
  end

  def recognize(id)
    stub_request(:post, endpoint).to_return do |request|
      result = JSON.parse(request.body).slice('contract', 'tenant_id', 'session_id', 'request_id', 'vad')
      { body: JSON.generate(result.merge(intent: 'stop', confidence: 0.97)), headers: { 'Content-Type' => 'application/json' } }
    end
    command = { schema_version: 1, expected_version: 1, audio: audio, mime: 'audio/ogg' }
    post path("/#{id}/commands"), headers: headers, params: command, as: :json
    expect(response).to have_http_status(:ok)
    response.parsed_body.fetch('proof')
  end

  it 'replays one encrypted session across both routes and rejects reuse for another text' do
    id = create_voice_session
    expect(Chartwebprem::StateRecord.find(id).payload.to_json).not_to include(input[:utterance])
    post path, headers: headers, params: input, as: :json
    expect(response.parsed_body).to include('id' => id, 'replayed' => true)
    expect(response.headers['Cache-Control']).to include('no-store')
    post path, headers: headers, params: input.merge(utterance: 'Changed'), as: :json
    expect(response).to have_http_status(:conflict)
  end

  it 'keeps text accessible when the renderer is not configured' do
    id = create_voice_session
    get path("/#{id}/audio"), headers: headers
    expect(response.body).to include('audio_unavailable')
    get path, headers: headers
    expect(response.parsed_body['items'].first).to include('text' => input[:utterance])
  end

  it 'does not expose a session to another administrator or account' do
    id = create_voice_session
    peer = create(:user, account: account, role: :administrator)
    get path("/#{id}/audio"), headers: peer.create_new_auth_token
    expect(response).to have_http_status(:not_found)
    foreign = create(:account)
    other = create(:user, account: foreign, role: :administrator)
    get path("/#{id}/audio", 'voice-tts', foreign), headers: other.create_new_auth_token
    expect(response).to have_http_status(:not_found)
  end

  it 'checks membership again before streaming' do
    id = create_voice_session
    account.account_users.find_by!(user_id: admin.id).update!(role: :agent)
    get path("/#{id}/audio"), headers: headers
    expect(response).to have_http_status(:forbidden)
  end

  it 'refuses unsupported locale, oversized text and caller-supplied identities' do
    [{ locale: 'invalid' }, { utterance: 'a' * 1501 }, { actor_id: admin.id }].each do |override|
      post path, headers: headers, params: input.merge(override), as: :json
      expect(response).to have_http_status(:bad_request)
    end
  end

  it 'binds consent to the session and rejects a duplicate confirmed command after reconnect' do
    id = create_voice_session
    proof = recognize(id)
    command = { schema_version: 1, expected_version: 1, proof: proof }
    patch path("/#{id}/commands"), headers: headers, params: command.merge(proof: 'invalid'), as: :json
    expect(response).to have_http_status(:bad_request)
    patch path("/#{id}/commands"), headers: headers, params: command, as: :json
    expect(response.parsed_body).to include('action' => 'stop')
    patch path("/#{id}/commands"), headers: headers, params: command, as: :json
    expect(response).to have_http_status(:conflict)
  end

  it 'rejects old versions and preserves the receipt after deletion' do
    id = create_voice_session
    delete path("/#{id}"), headers: headers, params: { schema_version: 1, expected_version: 9 }, as: :json
    expect(response).to have_http_status(:conflict)
    delete path("/#{id}"), headers: headers, params: { schema_version: 1, expected_version: 1 }, as: :json
    expect(response).to have_http_status(:no_content)
    post path, headers: headers, params: input, as: :json
    expect(response).to have_http_status(:conflict)
  end
end
