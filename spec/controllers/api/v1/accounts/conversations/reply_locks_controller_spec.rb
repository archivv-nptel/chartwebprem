require 'rails_helper'

RSpec.describe 'Conversation reply locks', type: :request do
  let(:account) { create(:account) }
  let(:inbox) { create(:inbox, account: account, channel: create(:channel_api, account: account)) }
  let(:conversation) { create(:conversation, account: account, inbox: inbox) }
  let(:agent) { create(:user, account: account, role: :agent) }
  let(:teammate) { create(:user, account: account, role: :agent) }
  let(:lock_url) { api_v1_account_conversation_reply_lock_url(account, conversation.display_id) }
  let(:messages_url) { api_v1_account_conversation_messages_url(account, conversation.display_id) }

  before do
    account.enable_features!(:conversation_reply_lock)
    create(:inbox_member, inbox: inbox, user: agent)
    create(:inbox_member, inbox: inbox, user: teammate)
  end

  def claim(user)
    post lock_url, headers: user.create_new_auth_token, as: :json
  end

  def send_message(user, **params)
    post messages_url, headers: user.create_new_auth_token, params: { content: 'Hello' }.merge(params), as: :json
  end

  it 'returns the original message once even after the lease changes hands' do
    send_message(agent, echo_id: 'echo-12')
    expect(response).to have_http_status(:success)
    original = response.parsed_body.fetch('id')
    delete lock_url, headers: agent.create_new_auth_token, as: :json
    claim(teammate)
    send_message(agent, echo_id: 'echo-12')
    expect(response.parsed_body.fetch('id')).to eq(original)
    expect(conversation.messages.count).to eq(1)
    expect(Chartwebprem::ReplySendReceipt.where(account: account).sole.message_id).to eq(original)
  end

  it 'rejects conflicting retries and invalid keys without persisting an extra reply' do
    send_message(agent, echo_id: 'echo-14')
    send_message(agent, echo_id: 'echo-14', content: 'different text')
    expect(response).to have_http_status(:conflict)
    send_message(agent, echo_id: 'x' * 129)
    expect(response).to have_http_status(:bad_request)
    expect(conversation.messages.count).to eq(1)
  end

  it 'keeps internal notes and unkeyed legacy replies independent' do
    send_message(agent, echo_id: 'echo-11', private: true)
    send_message(agent)
    expect(conversation.messages.count).to eq(2)
    expect(Chartwebprem::ReplySendReceipt.where(account: account)).to be_empty
  end

  it 'checks authentication and conversation access before reserving a reply' do
    post lock_url, as: :json
    expect(response).to have_http_status(:unauthorized)

    claim(create(:user, account: account, role: :agent))
    expect(response).to have_http_status(:unauthorized)

    claim(agent)
    expect(response).to have_http_status(:no_content)
  end

  it 'allows the owner to renew and blocks a second agent from reserving or sending' do
    claim(agent)
    expect(response).to have_http_status(:no_content)
    claim(agent)
    expect(response).to have_http_status(:no_content)
    claim(teammate)
    expect(response).to have_http_status(:conflict)

    send_message(teammate, private: 'false')
    expect(response).to have_http_status(:conflict)
    expect(response.parsed_body['code']).to eq('reply_locked')
    expect(conversation.messages).to be_empty
  end

  it 'guards direct sends without a heartbeat and permits split messages by the same agent' do
    send_message(agent)
    expect(response).to have_http_status(:ok)
    send_message(agent, content: 'Part two')
    expect(response).to have_http_status(:ok)

    send_message(teammate)
    expect(response).to have_http_status(:conflict)
    expect(conversation.messages.count).to eq(2)
  end

  it 'prevents template and numeric outgoing messages from bypassing the lock' do
    claim(agent)
    send_message(teammate, message_type: 'template')
    expect(response).to have_http_status(:conflict)

    send_message(teammate, message_type: Message.message_types[:outgoing])
    expect(response).to have_http_status(:conflict)
  end

  it 'leaves private notes and incoming messages available during a public reply' do
    claim(agent)
    send_message(teammate, private: 'true')
    expect(response).to have_http_status(:ok)
    expect(conversation.messages.last).to be_private

    send_message(teammate, message_type: 'incoming')
    expect(response).to have_http_status(:ok)
    expect(conversation.messages.last).to be_incoming

    send_message(teammate)
    expect(response).to have_http_status(:conflict)
  end

  it 'preserves bot delivery while an agent holds the reply lock' do
    bot = create(:agent_bot)
    create(:agent_bot_inbox, inbox: inbox, agent_bot: bot)
    claim(agent)

    post messages_url, headers: { api_access_token: bot.access_token.token }, params: { content: 'Bot message' }, as: :json
    expect(response).to have_http_status(:ok)
  end

  it 'keeps a failed reply retryable after a conflict' do
    failed = create(:message, account: account, inbox: inbox, conversation: conversation, message_type: :outgoing, status: :failed)
    claim(agent)
    post retry_api_v1_account_conversation_message_url(account, conversation.display_id, failed.id),
         headers: teammate.create_new_auth_token, as: :json

    expect(response).to have_http_status(:conflict)
    expect(failed.reload).to be_failed
  end

  it 'ignores existing leases when the feature is turned off' do
    claim(agent)
    account.disable_features!(:conversation_reply_lock)
    claim(teammate)
    expect(response).to have_http_status(:not_found)

    send_message(teammate)
    expect(response).to have_http_status(:ok)
  end

  it 'fails safely when the lock cannot be checked and hides infrastructure errors' do
    allow(Conversations::ReplyLock).to receive(:new).and_raise(Redis::CannotConnectError, 'redis-host')

    claim(agent)
    expect(response).to have_http_status(:service_unavailable)
    send_message(agent)
    expect(response).to have_http_status(:service_unavailable)
    expect(response.parsed_body).to eq('code' => 'reply_lock_unavailable', 'error' => I18n.t('conversations.reply_lock.unavailable'))
    expect(conversation.messages).to be_empty

    send_message(agent, private: true)
    expect(response).to have_http_status(:ok)
  end
end
