require 'rails_helper'

RSpec.describe 'Enterprise copilot sidecar access', type: :request do
  around { |example| with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(40)) { example.run } }

  let(:account) { create(:account) }
  let(:user) { create(:user, account: account) }
  let(:conversation) { create(:conversation, account: account) }
  let(:endpoint) { "/api/v2/chartwebprem/ts-ai-agent-co-pilot-sidecar/runs?account_id=#{account.id}" }
  let(:payload) { { version: 'internal.core.v1', conversation_id: conversation.display_id, tasks: { summarize: [] } } }
  let(:headers) { { 'Authorization' => "Bearer #{user.access_token.token}", 'Idempotency-Key' => 'client-2' } }

  before do
    account.enable_features!('captain_tasks', 'api_and_webhooks')
    create(:inbox_member, inbox: conversation.inbox, user: user)
  end

  it 'denies API tokens for a cloud account without API access' do
    allow(ChatwootApp).to receive(:chatwoot_cloud?).and_return(true)
    account.disable_features!('api_and_webhooks')
    post endpoint, headers: headers, params: payload, as: :json

    expect(response).to have_http_status(:forbidden)
    expect(CopilotSidecarRun.count).to eq(0)
  end

  it 'applies custom role changes to pending work and later reads' do
    post endpoint, headers: headers, params: payload, as: :json
    expect(response).to have_http_status(:accepted)
    url = response.parsed_body.fetch('events_url')
    role = create(:custom_role, account: account, permissions: ['conversation_participating_manage'])
    user.account_users.find_by!(account: account).update!(custom_role: role)

    expect(Captain::SummaryService).not_to receive(:new)
    perform_enqueued_jobs(only: CopilotSidecarJob)
    expect(CopilotSidecarRun.sole.checkpoints.last).to include('status' => 'failed', 'code' => 'R21_ACCESS_REVOKED')

    get url, headers: headers
    expect(response).to have_http_status(:unauthorized)
  end
end
