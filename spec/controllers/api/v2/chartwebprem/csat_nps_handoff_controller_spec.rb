require 'rails_helper'

RSpec.describe 'Survey invitations and receipts', type: :request do
  let(:account) { create(:account) }
  let(:publisher) { instance_double(Chartwebprem::SurveyPublisher) }
  let(:machine) { create(:user, account: account, role: :administrator) }
  let(:host) { create(:user, account: account, role: :administrator) }
  let(:widget) { create(:channel_widget, account: account) }
  let(:contact) { create(:contact, account: account) }
  let(:link) { create(:contact_inbox, contact: contact, inbox: widget.inbox, hmac_verified: true) }
  let!(:ticket) { create(:conversation, account: account, contact: contact, contact_inbox: link, inbox: widget.inbox) }
  let(:endpoint) { "/api/v1/widget/survey_invitation?website_token=#{widget.website_token}" }
  let(:token) { Widget::TokenService.new(payload: { source_id: link.source_id, inbox_id: widget.inbox.id }).generate_token }
  let(:secret) { SecureRandom.hex(32) }
  let(:choice) { { conversation_id: ticket.reload.display_id, schema_version: 1, accepted: true, survey_type: 'nps' } }
  let(:record) { Chartwebprem::SurveyInvitation.new(ticket).event }
  let(:job) { Chartwebprem::SurveyInvitationJob }

  around do |example|
    with_modified_env('CHARTWEBPREM_R22_SURVEY_SECRET' => secret, 'CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32),
                      'CHARTWEBPREM_R22_SURVEY_USER_ID' => machine.id.to_s,
                      'CHARTWEBPREM_R22_SURVEY_ACCOUNTS' => account.id.to_s,
                      'CHARTWEBPREM_R22_SURVEY_URL' => 'https://surveys.example.test/v1/invite') do
      example.run
    end
  end

  def choose(data = choice, key = 'consent')
    post endpoint, params: data, headers: { 'X-Auth-Token' => token, 'Idempotency-Key' => key }, as: :json
  end

  def send_score(score = 0, user = machine, tenant = account, at: Time.current, signing_key: secret)
    path = "/api/v2/chartwebprem/csat-nps-handoff-to-r22-surveys/invitations/#{record.id}/response?account_id=#{tenant.id}"
    body = { schema_version: 1, score: score }.to_json
    signature = Chartwebprem::RuntimePrimitives.hmac_sha256(signing_key, [at.to_i, tenant.id, record.id, body].join('.'))
    headers = { 'Content-Type' => 'application/json', 'Idempotency-Key' => record.id, 'X-Survey-Timestamp' => at.to_i.to_s,
                'X-Survey-Signature' => signature }
    post path, params: body, headers: user.create_new_auth_token.merge(headers)
  end

  def acknowledge
    allow(Chartwebprem::SurveyPublisher).to receive(:new).and_return(publisher)
  end

  it 'pins visitor choices to the observed ticket and rejects unsigned and stale callbacks' do
    get endpoint, headers: { 'X-Auth-Token' => token }
    expect(response.parsed_body).to include('conversation_id' => ticket.reload.display_id, 'status' => 'available')
    choose(choice.merge(conversation_id: ticket.display_id + 1))
    expect(response).to have_http_status(:conflict)
    choose
    send_score(at: 6.minutes.ago)
    expect(response).to have_http_status(:forbidden)
    send_score(signing_key: SecureRandom.hex(32))
    expect(response).to have_http_status(:forbidden)
  end

  it 'queues exactly once on resolution and stops on a reopen' do
    choose
    expect(response).to have_http_status(:created)
    expect(record.status).to eq('consented')
    choose
    expect(response).to have_http_status(:ok)
    expect { ticket.update!(status: :resolved) }.to have_enqueued_job(job).with(record.id)
    expect(record.reload.status).to eq('pending')
    ticket.update!(status: :open)
    job.perform_now(record.id)
    expect(record.reload.status).to eq('cancelled')
    expect(Chartwebprem::SurveyInvitation.events.count).to eq(1)
  end

  it 'blocks revoked, unverified and duplicate surveys' do
    choose
    choose(choice.merge(accepted: false))
    expect(response).to have_http_status(:conflict)
    choose(choice.merge(accepted: false), 'withdraw')
    ticket.update!(status: :resolved)
    expect(record.status).to eq('withdrawn')
    link.update!(hmac_verified: false)
    choose
    expect(response).to have_http_status(:not_found)
    link.update!(hmac_verified: true)
    widget.inbox.update!(csat_survey_enabled: true)
    choose
    expect(response).to have_http_status(:not_found)
  end

  it 'cancels a changed destination before any network request' do
    ticket.update!(status: :resolved)
    choose
    with_modified_env('CHARTWEBPREM_R22_SURVEY_URL' => 'https://other.example.test') { job.perform_now(record.id) }
    expect(record.reload.status).to eq('cancelled')
  end

  it 'retries the same invitation after lost acknowledgement and preserves the first observed score' do
    choose
    ticket.update!(status: :resolved)
    acknowledge
    allow(publisher).to receive(:call).and_raise(Chartwebprem::SurveyPublisher::Unavailable)
    job.perform_now(record.id)
    expect(record.reload.status).to eq('pending')
    allow(publisher).to receive(:call).and_return(true)
    travel_to(2.seconds.from_now) { job.perform_now(record.id) }
    job.perform_now(record.id)
    expect(publisher).to have_received(:call).with(record).twice
    expect(record.reload.status).to eq('delivered')
    send_score
    expect(response).to have_http_status(:created)
    send_score
    expect(response).to have_http_status(:ok)
    send_score(9)
    expect(response).to have_http_status(:conflict)
    expect(Chartwebprem::UsageLedger.count).to eq(1)
  end

  it 'forbids callbacks from another member or tenant and validates score bounds' do
    choose
    send_score
    expect(response).to have_http_status(:conflict)
    send_score(4, host)
    expect(response).to have_http_status(:forbidden)
    other = create(:account)
    create(:account_user, account: other, user: machine, role: :administrator)
    send_score(4, machine, other)
    expect(response).to have_http_status(:not_found)
    ticket.update!(status: :resolved)
    acknowledge
    allow(publisher).to receive(:call).and_return(true)
    job.perform_now(record.id)
    send_score(11)
    expect(response).to have_http_status(:bad_request)
    get "/api/v2/chartwebprem/csat-nps/invitations/conversations/#{ticket.display_id}?account_id=#{account.id}", headers: host.create_new_auth_token
    expect(response.parsed_body).to include('survey_type' => 'nps', 'status' => 'delivered')
  end

  it 'recovers an abandoned claim and checks current verification before transmission' do
    choose
    ticket.update!(status: :resolved)
    record.update!(status: 'sending', attempts: 1, updated_at: 2.minutes.ago)
    link.update!(hmac_verified: false)
    expect { job.perform_now }.to have_enqueued_job(job).with(record.id)
    job.perform_now(record.id)
    expect(record.reload.status).to eq('cancelled')
  end

  it 'denies a revoked receiver and refuses tampered receipts' do
    choose
    machine.account_users.find_by!(account: account).destroy!
    send_score
    expect(response.status).to be_in([401, 403, 404])
    record.update!(payload: record.payload.merge('survey_type' => 'csat'))
    ticket.update!(status: :resolved)
    expect(record.reload.status).to eq('cancelled')
  end

  it 'rolls back a queued invitation when the ticket resolution fails' do
    choose
    Conversation.transaction do
      ticket.update!(status: :resolved)
      raise ActiveRecord::Rollback
    end
    expect(ticket.reload).to be_open
    expect(record.status).to eq('consented')
  end
end
