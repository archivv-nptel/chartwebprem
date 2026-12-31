require 'rails_helper'

RSpec.describe 'R21-F52 ticket operation', type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:ticket) { create(:conversation, account: account) }
  let(:headers) { admin.create_new_auth_token.merge('Idempotency-Key' => 'receipt.1') }
  let(:setting) do
    Chartwebprem::StateRecord.create!(tenant_id: account.id, feature_id: 'R21-F52', entity_key: 'default', created_by: admin.id, payload: policy)
  end
  let(:input) { { conversation_id: ticket.display_id, expected_version: setting.version } }
  let(:records) { Chartwebprem::OperationReceipt.where(account: account, feature_id: 'R21-F52') }
  let(:office) { { zone: 'America/New_York', shifts: [[0, 0, 240]], holidays: [] } }
  let(:policy) { { offices: [office], pauses: [], target_minutes: 180 } }

  around { |example| with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32)) { example.run } }

  def submit(body = input, auth = headers, slug = 'business-hours-sla-clock')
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
    submit(input, headers, 'follow-the-sun-holiday-shift-business-hours-sla-clock')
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

  it 'counts three hours in a four-hour spring shift and five on the autumn fold' do
    ticket.update!(created_at: Time.utc(2026, 3, 8, 5))
    travel_to(Time.utc(2026, 3, 8, 8)) { submit }
    expect(response.parsed_body['result']).to include('elapsed_seconds' => 10_800, 'breached' => false)
    ticket.update!(created_at: Time.utc(2026, 11, 1, 4))
    travel_to(Time.utc(2026, 11, 1, 9)) { submit(input, admin.create_new_auth_token.merge('Idempotency-Key' => 'fall')) }
    expect(response.parsed_body['result']).to include('elapsed_seconds' => 18_000, 'breached' => true)
  end

  it 'unions offices and duplicate pauses while excluding the holiday part of a night shift' do
    ticket.update!(created_at: Time.utc(2026, 5, 2, 22))
    night = { zone: 'UTC', shifts: [[6, 1320, 120]], holidays: ['2026-05-03'] }
    pause = %w[2026-05-02T23:30:00Z 2026-05-03T00:30:00Z]
    setting.update!(payload: policy.merge(offices: [night, night], pauses: [pause, pause]))
    travel_to(Time.utc(2026, 5, 3, 2)) { submit }
    expect(response.parsed_body['result']).to include('working_seconds' => 7200, 'paused_seconds' => 1800, 'elapsed_seconds' => 5400)
  end

  it 'rejects an unknown zone instead of using the server timezone' do
    setting.update!(payload: policy.merge(offices: [office.merge(zone: 'Moon/Base')]))
    submit
    expect(response).to have_http_status(:bad_request)
  end

  context 'with a scheduled business clock' do
    let(:office) { { zone: 'UTC', shifts: (0..6).map { |day| [day, 0, 1440] }, holidays: [] } }
    let(:start) { Time.utc(2026, 3, 8, 9) }
    let(:clock) { Chartwebprem::SlaClock.find_by!(conversation: ticket) }

    before do
      ticket.update!(created_at: start, status: :open)
      travel_to(start + 1.hour) { submit }
    end

    def refresh
      Chartwebprem::RefreshSlaClocksJob.perform_now(account.id, clock.id)
    end

    it 'invalidates the old deadline and consumes a calendar revision once after an outage' do
      expect(clock.deadline_at).to eq(start + 3.hours)
      travel_to(start + 2.hours) do
        changed = policy.merge(offices: [office.merge(holidays: ['2026-03-08'])])
        patch "/api/v2/chartwebprem/business-hours-sla-clock/#{setting.id}?account_id=#{account.id}",
              params: { expected_version: 1, status: 'active', payload: changed }, headers: headers, as: :json
        expect(response).to have_http_status(:ok)
        expect(clock.reload.deadline_at).to be_nil
        expect { Chartwebprem::RefreshSlaClocksJob.perform_now }.to have_enqueued_job(Chartwebprem::RefreshSlaClocksJob).with(account.id, clock.id)
      end
      travel_to(start + 4.hours) do
        refresh
        expect(clock.reload.deadline_at).to eq(Time.utc(2026, 3, 9, 3))
        expect(clock.configuration_version).to eq(2)
        expect { refresh }.not_to(change { clock.reload.updated_at })
      end
    end

    it 'persists only the ticket pause, stops its timer, and resumes at the corrected deadline' do
      travel_to(start + 75.minutes) do
        ticket.update!(status: :snoozed, snoozed_until: 2.hours.from_now)
        refresh
        expect(clock.reload.status).to eq('paused')
        expect(clock.refresh_at).to be_nil
      end
      travel_to(start + 135.minutes) do
        ticket.update!(status: :open)
        refresh
        expect(clock.reload.deadline_at).to eq(start + 4.hours)
        expect(clock.elapsed_seconds).to eq(4500)
        expect(clock.pauses.sole.ended_at).to eq(Time.current)
      end
      travel_to(start + 4.hours + 1.second) do
        refresh
        expect(clock.reload.status).to eq('breached')
        expect(clock.refresh_at).to be_nil
      end
    end

    it 'revokes stale jobs after demotion and refuses cross-tenant reads' do
      travel_to(start + 4.hours) do
        Chartwebprem::RefreshSlaClocksJob.perform_now(create(:account).id, clock.id)
        expect(clock.reload.status).to eq('running')
        account.account_users.find_by!(user: admin).update!(role: :agent)
        refresh
        expect(clock.reload.status).to eq('blocked')
        get "/api/v2/chartwebprem/business-hours-sla-clock/#{setting.id}/clocks/#{ticket.display_id}?account_id=#{account.id}", headers: headers
        expect(response).to have_http_status(:forbidden)
      end
    end

    it 'does not count scheduled downtime twice or charge an extra working second when the shift ends' do
      travel_to(start + 70.minutes) do
        scheduled = [%w[2026-03-08T11:00:00Z 2026-03-08T12:00:00Z], %w[2026-03-08T11:00:00Z 2026-03-08T11:30:00Z]]
        setting.update!(version: 2, payload: policy.merge(pauses: scheduled))
        refresh
        slug = 'follow-the-sun-holiday-shift-business-hours-sla-clock'
        get "/api/v2/chartwebprem/#{slug}/#{setting.id}/clocks/#{ticket.display_id}?account_id=#{account.id}", headers: headers
        expect(response).to have_http_status(:ok)
        expect(Time.iso8601(response.parsed_body.fetch('deadline_at'))).to eq(start + 4.hours)
      end
    end
  end
end
