require 'rails_helper'

RSpec.describe 'R21-F66 ticket operation', type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:ticket) { create(:conversation, account: account) }
  let(:headers) { admin.create_new_auth_token.merge('Idempotency-Key' => 'receipt.1') }
  let(:setting) do
    Chartwebprem::StateRecord.create!(tenant_id: account.id, feature_id: 'R21-F66', entity_key: 'default', created_by: admin.id, payload: policy)
  end
  let(:input) { { conversation_id: ticket.display_id, expected_version: setting.version } }
  let(:records) { Chartwebprem::OperationReceipt.where(account: account, feature_id: 'R21-F66') }
  let(:policy) { { treatment_percent: 50, enabled: true } }

  around { |example| with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32)) { example.run } }

  def submit(body = input, auth = headers, slug = 'prompt-ab-experimentation')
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
    submit(input, headers, 'r16-support-script-ai-prompt-ab-experimentation')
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

  it 'keeps one exposure per customer across tickets even as the split changes' do
    submit
    first = response.parsed_body.fetch('result')
    expect(first['first_exposure']).to be(true)
    expect(first['bucket']).to be_between(0, 99)
    second = create(:conversation, account: account, contact: ticket.contact)
    setting.update!(version: 2, payload: policy.merge(treatment_percent: 90))
    submit({ conversation_id: second.display_id, expected_version: 2 }, headers.merge('Idempotency-Key' => 'two'))
    expect(response.parsed_body['result']).to eq(first.merge('first_exposure' => false))
    expect(Chartwebprem::PromptExperiment.where(tenant_id: account.id).count).to eq(1)
  end

  it 'does not assign a blocked customer' do
    ticket.contact.update!(blocked: true)
    submit
    expect(response).to have_http_status(:conflict)
    expect(records).to be_empty
  end

  it 'rejects a zero split and honors the kill switch' do
    setting.update!(payload: policy.merge(treatment_percent: 0))
    submit
    expect(response).to have_http_status(:bad_request)
    setting.update!(payload: policy.merge(enabled: false))
    submit
    expect(response).to have_http_status(:conflict)
  end

  context 'with presentation and outcome services' do
    let(:token) { { 'Authorization' => "Bearer #{admin.access_token.token}" } }
    let(:receipt) { records.sole }
    let(:events) { Chartwebprem::OutboxEvent.where(tenant_id: account.id, feature_id: 'R21-F66') }

    before do
      account.enable_features!('api_and_webhooks')
      submit
    end

    around do |example|
      with_modified_env('CHARTWEBPREM_R16_PROMPT_USER_ID' => admin.id.to_s, 'CHARTWEBPREM_R07_PROMPT_USER_ID' => admin.id.to_s) { example.run }
    end

    def observe(event, options = {}, credentials = token)
      path = "/api/v2/chartwebprem/prompt-ab-experimentation/#{setting.id}/operations/#{receipt.id}/observe?account_id=#{account.id}"
      post path, params: { arm: receipt.result['arm'], event: event, expected_version: 1 }.merge(options), headers: credentials, as: :json
    end

    it 'counts one actual presentation and a single eligible deflection without customer data' do
      expect(events).to be_empty
      observe('deflected')
      expect(response).to have_http_status(:conflict)
      observe('presented')
      expect(response).to have_http_status(:created)
      observe('presented')
      expect(response).to have_http_status(:ok)
      observe('deflected')
      expect(response).to have_http_status(:conflict)
    end

    it 'publishes one terminal outcome and no personal information' do
      observe('presented')
      travel 2.seconds do
        ticket.update!(status: :resolved)
        observe('deflected')
        expect(response).to have_http_status(:created)
        observe('deflected')
        expect(response).to have_http_status(:ok)
        observe('assisted')
        expect(response).to have_http_status(:conflict)
      end
      expect(events.pluck(:payload).pluck('event')).to match_array(%w[presented deflected])
      expect(events.pluck(:payload).flat_map(&:keys).uniq).to match_array(%w[arm assignment_id event experiment_id version observed_at])
    end

    it 'fails closed on invalid arms, inactive settings, spoofed subjects and revoked consent' do
      observe('presented', {}, headers)
      expect(response).to have_http_status(:forbidden)
      observe('presented', contact_id: ticket.contact_id)
      expect(response).to have_http_status(:bad_request)
      observe('presented', arm: receipt.result['arm'] == 'control' ? 'treatment' : 'control')
      expect(response).to have_http_status(:conflict)
      ticket.contact.update!(blocked: true)
      observe('presented')
      expect(response).to have_http_status(:conflict)
      setting.update!(status: 'degraded')
      observe('presented')
      expect(response).to have_http_status(:conflict)
      expect(events).to be_empty
    end

    it 'does not count an assisted resolution as a deflection' do
      observe('presented')
      travel 1.minute do
        ticket.update!(first_reply_created_at: Time.current, status: :resolved)
        observe('deflected')
        expect(response).to have_http_status(:conflict)
        observe('assisted')
        expect(response).to have_http_status(:created)
      end
      expect(events.count).to eq(2)
    end
  end
end
