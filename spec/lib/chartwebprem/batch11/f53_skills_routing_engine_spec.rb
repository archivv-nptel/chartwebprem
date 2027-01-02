require 'rails_helper'

RSpec.describe 'R21-F53 ticket operation', type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:ticket) { create(:conversation, account: account) }
  let(:headers) { admin.create_new_auth_token.merge('Idempotency-Key' => 'receipt.1') }
  let(:setting) do
    Chartwebprem::StateRecord.create!(tenant_id: account.id, feature_id: 'R21-F53', entity_key: 'default', created_by: admin.id, payload: policy)
  end
  let(:input) { { conversation_id: ticket.display_id, expected_version: setting.version } }
  let(:records) { Chartwebprem::OperationReceipt.where(account: account, feature_id: 'R21-F53') }
  let(:operator) { create(:user, account: account, role: :agent) }
  let(:profile) { { user_id: operator.id, capacity: 1, skills: ['billing'], languages: ['ar'] } }
  let(:policy) { { language: 'ar', skills: ['billing'], agents: [profile] } }

  before do
    ticket.inbox.update!(enable_auto_assignment: false)
    ticket.inbox.add_members([operator.id])
    OnlineStatusTracker.update_presence(account.id, 'User', operator.id)
    OnlineStatusTracker.set_status(account.id, operator.id, 'online')
  end

  around { |example| with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32)) { example.run } }

  def submit(body = input, auth = headers, slug = 'skills-routing-engine')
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
    submit(input, headers, 'skills-language-capacity-weighted-routing-engine')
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

  it 'assigns the eligible agent and prevents a second claim on the last slot' do
    submit
    expect(ticket.reload.assignee_id).to eq(operator.id)
    another = create(:conversation, account: account, inbox: ticket.inbox)
    submit(input.merge(conversation_id: another.display_id), headers.merge('Idempotency-Key' => 'other'))
    expect(response).to have_http_status(:conflict)
    expect(another.reload.assignee_id).to be_nil
    ticket.update!(status: :resolved)
    submit(input.merge(conversation_id: another.display_id), headers.merge('Idempotency-Key' => 'other'))
    expect(another.reload.assignee_id).to eq(operator.id)
  end

  it 'rejects agents missing a skill or current availability' do
    setting.update!(payload: policy.merge(skills: ['audit']))
    submit
    expect(response).to have_http_status(:conflict)
    setting.update!(payload: policy)
    OnlineStatusTracker.set_status(account.id, operator.id, 'busy')
    submit
    expect(response).to have_http_status(:conflict)
    expect(ticket.reload.assignee_id).to be_nil
  end

  it 'ranks free capacity by fraction and records the selected load' do
    other = create(:user, account: account, role: :agent)
    ticket.inbox.add_members([other.id])
    OnlineStatusTracker.update_presence(account.id, 'User', other.id)
    OnlineStatusTracker.set_status(account.id, other.id, 'online')
    [operator, other].each { |agent| create(:conversation, account: account, inbox: ticket.inbox, assignee: agent) }
    policy[:agents] = [profile.merge(capacity: 2), profile.merge(user_id: other.id, capacity: 4)]
    submit
    expect(ticket.reload.assignee_id).to eq(other.id)
    expect(records.sole.result).to include('open' => 1, 'capacity' => 4, 'assignee_id' => other.id)
  end

  it 'keeps the oldest ticket ahead of later claims' do
    older = create(:conversation, account: account, inbox: ticket.inbox, created_at: 1.day.ago)
    submit
    expect(response).to have_http_status(:conflict)
    submit(input.merge(conversation_id: older.display_id))
    expect(older.reload.assignee_id).to eq(operator.id)
  end

  it 'cannot assign an agent removed from the inbox' do
    ticket.inbox.remove_members([operator.id])
    submit
    expect(response).to have_http_status(:conflict)
  end

  it 'refuses to compete with the inbox assignment writer' do
    ticket.inbox.update!(enable_auto_assignment: true)
    submit
    expect(response).to have_http_status(:conflict)
    expect(records).to be_empty
  end

  context 'with signed shift and language observations' do
    let(:policy) { { source: 'R38/R18', agents: [profile] } }
    let(:classifier) { SecureRandom.hex(32) }
    let(:roster) { SecureRandom.hex(32) }
    let(:period) { { 'observed_at' => 1.minute.ago.utc.iso8601, 'expires_at' => 30.minutes.from_now.utc.iso8601 } }
    let(:shift) { { 'finish' => 1.hour.from_now.utc.iso8601, 'start' => 1.hour.ago.utc.iso8601, 'user_id' => operator.id } }

    around do |test|
      with_modified_env('CHARTWEBPREM_R38_ROUTING_KEY' => classifier, 'CHARTWEBPREM_R18_ROUTING_KEY' => roster) { test.run }
    end

    def signal(issuer, key, data, secret)
      data = period.merge(data).sort.to_h
      signature = OpenSSL::HMAC.hexdigest('SHA256', secret, JSON.generate([issuer, account.id, key, data]))
      Chartwebprem::StateRecord.create!(tenant_id: account.id, feature_id: 'R21-F53', entity_key: key,
                                        payload: { data: data, signature: signature }, created_by: admin.id)
    end

    def classify(conversation, language)
      signal('R38', "class.#{conversation.id}", { 'language' => language, 'skills' => ['billing'] }, classifier)
    end

    it 'lets a classified ticket proceed past an older ticket in another language' do
      older = create(:conversation, account: account, inbox: ticket.inbox, created_at: 1.day.ago)
      classify(older, 'en')
      classify(ticket, 'ar')
      signal('R18', "shifts.#{ticket.inbox_id}", { 'shifts' => [shift] }, roster)
      submit
      expect(response).to have_http_status(:created)
      expect(ticket.reload.assignee_id).to eq(operator.id)
      expect(records.sole.result).to include('language' => 'ar', 'skills' => ['billing'], 'inputs' => 'R38/R18')
    end

    it 'keeps the oldest eligible language request first and rejects a changed signature' do
      older = create(:conversation, account: account, inbox: ticket.inbox, created_at: 1.hour.ago)
      classify(older, 'ar')
      row = classify(ticket, 'ar')
      signal('R18', "shifts.#{ticket.inbox_id}", { 'shifts' => [shift] }, roster)
      submit
      expect(response).to have_http_status(:conflict)
      older.update!(status: :resolved)
      row.update!(payload: row.payload.merge('signature' => 'untrusted'))
      submit
      expect(response).to have_http_status(:conflict)
      expect(ticket.reload.assignee_id).to be_nil
    end

    it 'does not let an unverified older observation starve the queue' do
      older = create(:conversation, account: account, inbox: ticket.inbox, created_at: 1.hour.ago)
      old = classify(older, 'ar')
      old.update!(payload: old.payload.merge('signature' => 'wrong'))
      classify(ticket, 'ar')
      signal('R18', "shifts.#{ticket.inbox_id}", { 'shifts' => [shift] }, roster)
      submit
      expect(response).to have_http_status(:created)
      expect(ticket.reload.assignee_id).to eq(operator.id)
      expect(older.reload.assignee_id).to be_nil
    end

    it 'prevents a shift observation from being copied between inboxes' do
      classify(ticket, 'ar')
      row = signal('R18', "shifts.#{ticket.inbox_id + 1}", { 'shifts' => [shift] }, roster)
      row.update!(entity_key: "shifts.#{ticket.inbox_id}")
      submit
      expect(response).to have_http_status(:conflict)
      expect(records).to be_empty
    end

    it 'refuses an off-shift agent and an expired observation' do
      classify(ticket, 'ar')
      signal('R18', "shifts.#{ticket.inbox_id}", { 'shifts' => [shift.merge('finish' => Time.current.utc.iso8601)] }, roster)
      submit
      expect(response).to have_http_status(:conflict)
      travel 31.minutes do
        submit
        expect(response).to have_http_status(:conflict)
      end
      expect(records).to be_empty
    end
  end
end
