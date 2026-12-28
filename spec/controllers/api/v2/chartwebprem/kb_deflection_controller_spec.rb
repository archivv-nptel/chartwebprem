require 'rails_helper'

RSpec.describe 'KB Deflection operations', type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:headers) { admin.create_new_auth_token.merge('Idempotency-Key' => 'create-001') }
  let(:valid) { { title: 'Reset password', body: 'Reset a password from settings.' }.merge(schema_version: 1) }
  let(:changed) { { title: 'Updated' } }

  around { |example| with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32)) { example.run } }

  def endpoint(path = '', slug = 'kb-deflection', tenant = account)
    "/api/v2/chartwebprem/#{slug}/articles#{path}?account_id=#{tenant.id}"
  end

  def submit
    post endpoint, params: valid, headers: headers, as: :json
    expect(response).to have_http_status(:created)
    expect(response.headers['Cache-Control']).to include('no-store')
    response.parsed_body.fetch('id')
  end

  it 'persists exactly one operation across retries on both routes and refuses changed input' do
    id = submit
    post endpoint('', 'r42-knowledge-base-autonomous-deflection'), params: valid, headers: headers, as: :json
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include('id' => id, 'replayed' => true)
    post endpoint, params: valid.merge(changed), headers: headers, as: :json
    expect(response).to have_http_status(:conflict)
    get endpoint, headers: headers
    expect(response.parsed_body.fetch('articles').pluck('id')).to eq([id])
  end

  it 'checks optimistic versions on update and deletion and preserves the tombstone' do
    path = "/#{submit}"
    patch endpoint(path), params: changed.merge(schema_version: 1, expected_version: 1), headers: headers, as: :json
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body['version']).to eq(2)
    patch endpoint(path), params: changed.merge(schema_version: 1, expected_version: 1), headers: headers, as: :json
    expect(response).to have_http_status(:conflict)
    delete endpoint(path), params: { schema_version: 1, expected_version: 1 }, headers: headers, as: :json
    expect(response).to have_http_status(:conflict)
    delete endpoint(path), params: { schema_version: 1, expected_version: 2 }, headers: headers, as: :json
    expect(response).to have_http_status(:no_content)
    post endpoint, params: valid, headers: headers, as: :json
    expect(response).to have_http_status(:conflict)
  end

  it 'rejects invalid schemas, untrusted attributes, missing keys and spoofed identity' do
    [valid.merge(schema_version: 2), valid.merge(actor_id: 3), { schema_version: 1 }].each do |invalid|
      post endpoint, params: invalid, headers: headers, as: :json
      expect(response).to have_http_status(:bad_request)
    end
    post endpoint, params: valid, headers: headers.except('Idempotency-Key'), as: :json
    expect(response).to have_http_status(:bad_request)
    get endpoint, headers: headers.merge('X-Tenant-Id' => '999999')
    expect(response).to have_http_status(:forbidden)
    agent = create(:user, account: account, role: :agent)
    get endpoint, headers: agent.create_new_auth_token
    expect(response).to have_http_status(:forbidden)
  end

  it 'isolates records and resumes the audit event stream without private inputs' do
    id = submit
    other = create(:account)
    user = create(:user, account: other, role: :administrator)
    get endpoint("/#{id}", 'kb-deflection', other), headers: user.create_new_auth_token
    expect(response).to have_http_status(:not_found)
    get endpoint('/stream'), headers: headers
    expect(response.media_type).to eq('text/event-stream')
    expect(response.body).to include(id, 'operation.progress', 'checksum')
    expect(response.body).not_to include('welcome', 'Reset password', 'Priority')
    get endpoint('/stream'), headers: headers.merge('Last-Event-ID' => '1')
    expect(response.body).not_to include(id)
  end

  it 'returns grounded answers only and sends unmatched or metadata-only requests to an agent' do
    id = submit
    portal = create(:portal, account: account)
    source = create(:article, portal: portal, account: account, title: valid[:title], content: valid[:body])
    attrs = { schema_version: 1, portal_id: portal.id, query: 'reset password' }
    post endpoint('/deflect'), params: attrs, headers: headers, as: :json
    expect(response.parsed_body).to include('article_id' => id, 'answer_excerpt' => valid[:body])
    expect(response.parsed_body.dig('source', 'source_id')).to eq(source.id)
    post endpoint('/deflect'), params: attrs.merge(query: 'monsoon', min_confidence: 0), headers: headers, as: :json
    expect(response.parsed_body).to include('decision' => 'escalate_to_agent', 'citations' => [])
    source.update!(content: 'Old text withdrawn.')
    post endpoint('/deflect'), params: attrs, headers: headers, as: :json
    expect(response.parsed_body['deflected']).to be(false)
    source.update!(content: valid[:body], meta: { noindex: true })
    post endpoint('/deflect'), params: attrs, headers: headers, as: :json
    expect(response.parsed_body['deflected']).to be(false)
    post endpoint('/deflect'), params: attrs.merge(portal_id: create(:portal).id), headers: headers, as: :json
    expect(response).to have_http_status(:not_found)
  end

  it 'requires bounded clocks and compacts an accepted update without changing content' do
    id = submit
    delta = valid.merge(title: 'Revised', tags: [], rules: [], delta_id: 'r42-1', expected_version: 1, lamport_clock: 2,
                        vector_clock: { primary: 1, publisher: 1 })
    post endpoint("/#{id}/delta"), params: delta.merge(vector_clock: { primary: -1 }), headers: headers, as: :json
    expect(response).to have_http_status(:bad_request)
    post endpoint("/#{id}/delta"), params: delta, headers: headers, as: :json
    expect(response.parsed_body.dig('article', 'payload', 'title')).to eq('Revised')
    post endpoint("/#{id}/compact"), params: { schema_version: 1, expected_version: 2 }, headers: headers, as: :json
    expect(response.parsed_body['pruned_deltas']).to eq(1)
    expect(response.parsed_body.dig('article', 'payload', 'title')).to eq('Revised')
  end
end
