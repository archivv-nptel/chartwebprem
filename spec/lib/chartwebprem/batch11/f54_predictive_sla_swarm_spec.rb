require 'rails_helper'

RSpec.describe 'R21-F54 ticket operation', type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:ticket) { create(:conversation, account: account) }
  let(:headers) { admin.create_new_auth_token.merge('Idempotency-Key' => 'receipt.1') }
  let(:setting) do
    Chartwebprem::StateRecord.create!(tenant_id: account.id, feature_id: 'R21-F54', entity_key: 'default', created_by: admin.id, payload: policy)
  end
  let(:input) { { conversation_id: ticket.display_id, expected_version: setting.version } }
  let(:records) { Chartwebprem::OperationReceipt.where(account: account, feature_id: 'R21-F54') }
  let(:policy) { { target_minutes: 30, manager_id: admin.id, backlog_threshold: 1 } }

  around { |example| with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32)) { example.run } }

  def submit(body = input, auth = headers, slug = 'predictive-sla-swarm')
    post "/api/v2/chartwebprem/#{slug}/#{setting.id}/operations?account_id=#{account.id}", params: body, headers: auth, as: :json
  end

  it 'scopes the operation to the current administrator and rejects a foreign setting' do
    submit(input, {})
    expect(response).to have_http_status(:unauthorized)
    agent = create(:user, account: account, role: :agent)
    submit(input, agent.create_new_auth_token.merge('x-actor-roles' => 'administrator'))
    expect(response).to have_http_status(:forbidden)
    other = create(:account)
    setting.update!(tenant_id: other.id)
    submit
    expect(response).to have_http_status(:not_found)
    expect(records).to be_empty
  end

  it 'rejects malformed data, missing keys and stale or disabled settings before acting' do
    submit(input.merge(conversation_id: '2'))
    expect(response).to have_http_status(:bad_request)
    submit(input.merge(tenant_id: 1))
    expect(response).to have_http_status(:bad_request)
    submit(input, headers.except('Idempotency-Key'))
    expect(response).to have_http_status(:bad_request)
    submit(input.merge(expected_version: 99))
    expect(response).to have_http_status(:conflict)
    setting.update!(status: 'degraded')
    submit
    expect(response).to have_http_status(:conflict)
    expect(records).to be_empty
  end

  it 'commits a single receipt, replays it under the other slug and rejects key reuse' do
    submit
    expect(response).to have_http_status(:created)
    expect(response.headers['Cache-Control']).to include('no-store')
    receipt = response.parsed_body
    expect(receipt['result']).to be_present
    submit(input, headers, 'predictive-sla-breach-auto-swarm-escalation')
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq(receipt)
    another = create(:conversation, account: account)
    submit(input.merge(conversation_id: another.display_id))
    expect(response).to have_http_status(:conflict)
    expect(records.count).to eq(1)
  end

  it 'does not create receipts for malformed or injected policy fields' do
    setting.update!(payload: { invalid: true })
    submit
    expect(response).to have_http_status(:bad_request)
    expect(records).to be_empty
  end

  it 'holds the check until the last fifteen minutes and records one alert' do
    submit
    record = records.first
    job = Chartwebprem::BreachWatchJob
    job.perform_now(account.id, record.id)
    expect(record.reload.result['status']).to eq('scheduled')
    travel_to(ticket.created_at + 16.minutes) do
      2.times { job.perform_now(account.id, record.id) }
    end
    expect(record.reload.result['status']).to eq('alerted')
    expect(record.result['manager_id']).to eq(admin.id)
  end

  it 'cancels a stale scheduled check on policy change' do
    submit
    setting.update!(version: 2)
    travel_to(ticket.created_at + 16.minutes) { Chartwebprem::BreachWatchJob.perform_now(account.id, records.first.id) }
    expect(records.first.reload.result['status']).to eq('cancelled')
  end

  it 'cancels a resolved ticket and prevents escalation to an ordinary agent' do
    submit
    ticket.update!(status: :resolved)
    travel_to(ticket.created_at + 16.minutes) { Chartwebprem::BreachWatchJob.perform_now(account.id, records.first.id) }
    expect(records.first.reload.result['status']).to eq('cancelled')
    agent = create(:user, account: account, role: :agent)
    setting.update!(payload: policy.merge(manager_id: agent.id))
    submit(input, headers.merge('Idempotency-Key' => 'another'))
    expect(response).to have_http_status(:not_found)
  end

  it 'queues a missed timer after the scheduled time even if the original worker stopped' do
    submit
    record = records.sole
    travel_to(ticket.created_at + 16.minutes) do
      expect { Chartwebprem::BreachWatchJob.perform_now }.to have_enqueued_job(Chartwebprem::BreachWatchJob).with(account.id, record.id)
    end
  end

  it 'restricts replay and durable acknowledgements to the assigned manager' do
    submit
    record = records.sole
    other = create(:user, account: account, role: :administrator)
    endpoint = "/api/v2/chartwebprem/predictive-sla-swarm/#{setting.id}/alerts"
    ack = "#{endpoint}/#{record.id}/acknowledge?account_id=#{account.id}"
    travel_to(ticket.created_at + 16.minutes) do
      Chartwebprem::BreachWatchJob.perform_now(account.id, record.id)
      get "#{endpoint}?account_id=#{account.id}", headers: headers
      expect(response.parsed_body['alerts'].sole).to include('id' => record.id, 'conversation_id' => ticket.display_id)
      expect(response.headers['Cache-Control']).to include('no-store')
      post ack, headers: other.create_new_auth_token
      expect(response).to have_http_status(:not_found)
      post ack, headers: headers
      expect(response).to have_http_status(:ok)
      initial = response.parsed_body
      expect(initial['status']).to eq('acknowledged')
      post ack, headers: headers
      expect(response.parsed_body).to eq(initial)
      get "#{endpoint}?account_id=#{account.id}", headers: headers
      expect(response.parsed_body['alerts']).to be_empty
    end
  end

  it 'rechecks a low backlog and suppresses stale manager access before the deadline' do
    setting.update!(payload: policy.merge(backlog_threshold: 2))
    submit
    record = records.sole
    travel_to(ticket.created_at + 16.minutes) do
      Chartwebprem::BreachWatchJob.perform_now(account.id, record.id)
      expect(record.reload.result['status']).to eq('scheduled')
      account.account_users.find_by!(user_id: admin.id).update!(role: :agent)
    end
    travel_to(ticket.created_at + 18.minutes) do
      Chartwebprem::BreachWatchJob.perform_now(account.id, record.id)
      expect(record.reload.result['status']).to eq('cancelled')
    end
  end
end
