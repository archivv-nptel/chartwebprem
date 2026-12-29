require 'rails_helper'

RSpec.describe 'Assignment policy workflow bridge', type: :request do
  let(:account) { create(:account) }
  let(:actor) { create(:user, account: account, role: :administrator) }
  let(:headers) { actor.create_new_auth_token.merge('Idempotency-Key' => 'sync-1') }
  let(:policy) { create(:assignment_policy, account: account) }
  let(:input) { { schema_version: 1, policy_id: policy.id } }
  let(:events) { Chartwebprem::Batch3::F13CloudeventsBridge.events(account.id) }

  around do |example|
    with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32), 'CHARTWEBPREM_R03_ACCOUNTS' => account.id.to_s,
                      'CHARTWEBPREM_R03_URL' => 'https://service.example.test/ingest') { example.run }
  end

  def path(suffix = '', slug = 'cloudevents-bridge')
    "/api/v2/chartwebprem/#{slug}/events#{suffix}?account_id=#{account.id}"
  end

  def submit(data = input, auth = headers)
    post path, params: data, headers: auth, as: :json
  end

  it 'reserves an audited request and returns the same event without duplicate charges' do
    policy
    expect { submit }.to change(events, :count).by(1)
    expect(response).to have_http_status(:created)
    id = response.parsed_body.fetch('id')
    expect { submit }.not_to change(Chartwebprem::UsageLedger, :count)
    expect(response.parsed_body).to include('id' => id, 'replayed' => true)
    submit(input.merge(policy_id: create(:assignment_policy, account: account).id))
    expect(response).to have_http_status(:conflict)
  end

  it 'forbids agents and rejects unknown fields, missing keys or foreign policies' do
    submit(input, create(:user, account: account, role: :agent).create_new_auth_token)
    expect(response).to have_http_status(:forbidden)
    submit(input.merge(target_url: 'https://test.example'))
    expect(response).to have_http_status(:bad_request)
    submit(input, headers.except('Idempotency-Key'))
    expect(response).to have_http_status(:bad_request)
    submit(input.merge(policy_id: create(:assignment_policy).id))
    expect(response).to have_http_status(:not_found)
  end

  it 'keeps mandatory event and usage writes in one transaction' do
    policy
    with_modified_env('CHARTWEBPREM_R03_URL' => nil) do
      expect { submit }.not_to change(Chartwebprem::UsageLedger, :count)
    end
    expect(response).to have_http_status(:service_unavailable)
    expect { submit }.to change(events, :count).by(1)
  end

  it 'streams statuses through the long alias and only redrives a matching dead letter' do
    submit
    row = events.find(response.parsed_body.fetch('id'))
    row.update!(status: 'dead', attempts: 5)
    get path('/stream', 'r03-cloudevents-durable-workflow-bridge'), headers: headers
    expect(response.body).to include('workflow.progress', row.id)
    [4, 5, 5].zip([409, 200, 409]).each do |version, status|
      post path("/#{row.id}/redrive"), params: { schema_version: 1, expected_version: version }, headers: headers, as: :json
      expect(response.status).to eq(status)
    end
    expect(row.reload.status).to eq('pending')
  end
end
