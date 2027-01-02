require 'rails_helper'

RSpec.describe 'R21-F46 ticket operation', type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:ticket) { create(:conversation, account: account) }
  let(:headers) { admin.create_new_auth_token.merge('Idempotency-Key' => 'receipt.1') }
  let(:setting) do
    Chartwebprem::StateRecord.create!(tenant_id: account.id, feature_id: 'R21-F46', entity_key: 'default', created_by: admin.id, payload: policy)
  end
  let(:input) { { conversation_id: ticket.display_id, expected_version: setting.version } }
  let(:records) { Chartwebprem::OperationReceipt.where(account: account, feature_id: 'R21-F46') }
  let(:policy) { { window_hours: 72 } }
  let(:outbox) { Chartwebprem::OutboxEvent.where(tenant_id: account.id, feature_id: 'R21-F46') }

  before do
    ticket.update!(status: :resolved)
    ReportingEvent.create!(account: account, conversation: ticket, value: 5, name: 'conversation_resolved', event_end_time: Time.current)
  end

  def check_due
    record = records.first
    travel_to(Time.iso8601(record.result['due_at']) + 1.second) do
      2.times { Chartwebprem::FollowUpCheckJob.perform_now(account.id, record.id) }
    end
    record.reload.result
  end

  around { |example| with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32)) { example.run } }

  def submit(body = input, auth = headers, slug = 'reopen-guard')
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
    submit(input, headers, 'autonomous-post-resolution-follow-up-reopen-guard')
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

  it 'excludes reopened tickets and never assumes a billable outcome' do
    submit
    ticket.update!(status: :open)
    expect(check_due).to include('status' => 'reopened', 'billing_eligible' => false)
    expect(outbox).to be_empty
  end

  it 'fails closed when consent is absent or revoked' do
    ticket.contact.update!(custom_attributes: { allow_resolution_follow_up: true })
    submit
    ticket.contact.update!(custom_attributes: { allow_resolution_follow_up: false })
    expect(check_due['status']).to eq('suppressed')
    expect(outbox).to be_empty
  end

  it 'emits a single request after 72 hours for a consented customer on duplicate delivery' do
    ticket.contact.update!(custom_attributes: { allow_resolution_follow_up: true })
    submit
    Chartwebprem::FollowUpCheckJob.perform_now(account.id, records.first.id)
    expect(outbox.count).to eq(0)
    expect(check_due['status']).to eq('awaiting_delivery')
    expect(outbox.count).to eq(1)
    expect(outbox.first.payload['receipt_id']).to eq(records.first.id)
  end

  it 'prevents separate request keys from scheduling the same resolution twice' do
    submit
    submit(input, headers.merge('Idempotency-Key' => 'two'))
    expect(response).to have_http_status(:conflict)
    expect(records.count).to eq(1)
  end

  context 'when the administrator selects an approved widget message' do
    let(:policy) { { window_hours: 72, widget_text: 'Is everything working now?' } }

    before { ticket.contact.update!(custom_attributes: { allow_resolution_follow_up: true }) }

    def deliver
      row = records.sole
      travel_to(Time.iso8601(row.result['due_at']) + 2.seconds) do
        2.times { Chartwebprem::DeliverFollowUpJob.perform_now(account.id, row.id) }
      end
      row.reload.result
    end

    it 'publishes once in the widget without starting a second email or billing the result' do
      submit
      check_due
      result = deliver
      expect(result).to include('status' => 'published', 'billing_eligible' => false)
      message = ticket.messages.template.sole
      expect(result['message_id']).to eq(message.id)
      expect(message.content).to eq(policy[:widget_text])
      expect(message).not_to be_email_notifiable_message
      expect(ticket.reload).to be_resolved
      expect(outbox.sole.attempts).to eq(1)
    end

    it 'rechecks a consent withdrawal while the outbox message is queued' do
      submit
      check_due
      ticket.contact.update!(custom_attributes: { allow_resolution_follow_up: false })
      expect(deliver['status']).to eq('suppressed')
      expect(ticket.messages.template).to be_empty
    end

    it 'cancels a queued message when its owner loses access' do
      submit
      check_due
      account.account_users.find_by!(user: admin).update!(role: :agent)
      expect(deliver['status']).to eq('cancelled')
      expect(outbox.sole.status).to eq('cancelled')
    end

    it 'honors a per-ticket opt-out even if a contact had previously opted in' do
      submit
      check_due
      Chartwebprem::ReopenGuard.create!(tenant_id: account.id, ticket_id: ticket.id, guard_state: 'closed', customer_opted_out: true)
      expect(deliver['status']).to eq('suppressed')
    end

    it 'refuses a new resolution or reopen before the second check' do
      submit
      check_due
      ticket.update!(status: :open)
      expect(deliver['status']).to eq('reopened')
      expect(ticket.messages.template).to be_empty
    end
  end
end
