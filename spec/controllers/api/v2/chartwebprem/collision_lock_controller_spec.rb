require 'rails_helper'

RSpec.describe 'Roadmap conversation leases', type: :request do
  let(:account) { create(:account) }
  let(:owner) { create(:user, account: account, role: :administrator) }
  let(:other) { create(:user, account: account, role: :administrator) }
  let(:conversation) { create(:conversation, account: account) }
  let(:prefix) { '/api/v2/chartwebprem/' }
  let(:suffix) { "/conversations/#{conversation.display_id}/lease?account_id=#{account.id}" }
  let(:short) { "#{prefix}collision-lock#{suffix}" }
  let(:long) { "#{prefix}multiplayer-agent-collision-lock-live-co-drafting#{suffix}" }

  before { account.enable_features!(:conversation_reply_lock) }

  around { |example| with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(40)) { example.run } }

  it 'shares the lease between both aliases and enforces ownership before release' do
    post short, headers: owner.create_new_auth_token
    expect(response).to have_http_status(:no_content)
    expect(response.headers['Cache-Control']).to include('no-store')
    delete long, headers: other.create_new_auth_token
    expect(response).to have_http_status(:conflict)
    delete long, headers: owner.create_new_auth_token
    expect(response).to have_http_status(:no_content)
    post long, headers: other.create_new_auth_token
    expect(response).to have_http_status(:no_content)
  end

  it 'denies holder spoofing, foreign accounts and invisible inboxes' do
    post long, headers: owner.create_new_auth_token, params: { lock_holder_id: other.id }, as: :json
    expect(response).to have_http_status(:bad_request)
    post short, headers: create(:user).create_new_auth_token
    expect(response).to have_http_status(:unauthorized)
    post short, headers: create(:user, account: account, role: :agent).create_new_auth_token
    expect(response).to have_http_status(:unauthorized)
    expect(Chartwebprem::CollisionLock.where(tenant_id: account.id)).to be_empty
  end
end
