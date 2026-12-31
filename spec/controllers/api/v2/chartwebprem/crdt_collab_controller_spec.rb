require 'rails_helper'

RSpec.describe 'Draft collaboration', type: :request do
  let(:account) { create(:account) }
  let(:conversation) { create(:conversation, account: account) }
  let(:user) { create(:user, account: account, role: :administrator) }
  let(:headers) { user.create_new_auth_token }
  let(:base) { "/api/v2/chartwebprem/crdt-collab/drafts/#{conversation.display_id}" }
  let(:path) { "#{base}/session?account_id=#{account.id}" }

  around do |example|
    with_modified_env('CHARTWEBPREM_R11_WS_URL' => 'wss://r11.example.test', 'CHARTWEBPREM_R11_TICKET_SECRET' => SecureRandom.hex(32),
                      'CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32)) { example.run }
  end

  it 'isolates recovery state from public sends and private notes on both paths' do
    post path, headers: headers, params: { schema_version: 1 }, as: :json
    expect(response).to have_http_status(:ok)
    expect(response.headers['Cache-Control']).to include('no-store')
    put "#{base}/checkpoint?account_id=#{account.id}", headers: headers, params: { schema_version: 1, version: 0, checkpoint: 'AAA=' }, as: :json
    expect(response).to have_http_status(:ok)
    post path.sub('crdt-collab', 'r11-crdt-multiplayer-co-editing-presence'), headers: headers, params: { schema_version: 1 }, as: :json
    expect(response.parsed_body['checkpoint']).to eq('AAA=')
    expect(conversation.messages.count).to eq(0)
  end

  it 'denies tenant substitution, unknown fields and agents outside the inbox' do
    post "#{base}/session?account_id=#{create(:account).id}", headers: headers, params: { schema_version: 1 }, as: :json
    expect(response).to have_http_status(:unauthorized).or have_http_status(:forbidden)
    post path, headers: headers, params: { schema_version: 1, role: 'administrator' }, as: :json
    expect(response).to have_http_status(:bad_request)
    user.account_users.find_by!(account: account).update!(role: :agent)
    post path, headers: headers, params: { schema_version: 1 }, as: :json
    expect(response).to have_http_status(:not_found)
  end
end
