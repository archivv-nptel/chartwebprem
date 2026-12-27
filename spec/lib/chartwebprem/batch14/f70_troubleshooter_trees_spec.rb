require 'rails_helper'

RSpec.describe 'Widget troubleshooting', type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:widget) { create(:channel_widget, account: account) }
  let(:headers) { admin.create_new_auth_token.merge('Idempotency-Key' => 'first') }
  let(:root) { '/api/v2/chartwebprem/troubleshooter-trees' }
  let(:public_url) { "/widget/#{widget.website_token}/troubleshooter" }
  let(:steps) do
    { 'question' => { 'text' => 'Fixed?', 'choices' => { 'Yes' => 'ok', 'No' => 'support' } },
      'ok' => { 'text' => 'Done', 'outcome' => 'solved' }, 'support' => { 'text' => 'Ask an agent', 'outcome' => 'agent' } }
  end
  let(:payload) { { 'start' => 'question', 'publish' => true, 'steps' => steps } }
  let(:body) { { entity_key: "widget.#{widget.id}", payload: payload } }

  around { |example| with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32)) { example.run } }

  def save
    post "#{root}?account_id=#{account.id}", params: body, headers: headers, as: :json
  end

  it 'publishes only to the selected widget and previews both route forms without customer identity' do
    save
    expect(response).to have_http_status(:created)
    id = response.parsed_body['id']
    get "#{root}/#{id}/preview?account_id=#{account.id}", headers: headers
    expect(response.parsed_body['steps']).to eq(steps)
    get "/api/v2/chartwebprem/interactive-product-troubleshooter-decision-trees/#{id}/preview?account_id=#{account.id}", headers: headers
    expect(response.parsed_body['steps']).to eq(steps)
    expect { get public_url }.not_to change(Contact, :count)
    expect(response.headers['Cache-Control']).to include('no-store')
    expect(response.parsed_body.keys.sort).to eq(%w[start steps version])
    get "/widget/#{create(:channel_widget).website_token}/troubleshooter"
    expect(response).to have_http_status(:no_content)
  end

  it 'keeps unpublished trees private' do
    payload['publish'] = false
    save
    expect(response).to have_http_status(:created)
    get public_url
    expect(response).to have_http_status(:no_content)
  end

  it 'rejects cycles and disconnected steps before storing them' do
    steps['question']['choices']['No'] = 'question'
    save
    expect(response).to have_http_status(:bad_request)
    steps['question']['choices'].delete('No')
    save
    expect(response).to have_http_status(:bad_request)
    expect(Chartwebprem::StateRecord.where(tenant_id: account.id)).to be_empty
  end

  it 'rejects arbitrary extra content, blank labels, missing nodes and unknown outcomes' do
    steps['ok']['outcome'] = 'pay'
    save
    expect(response).to have_http_status(:bad_request)
    steps['ok']['outcome'] = 'solved'
    steps['question']['choices'][' '] = 'support'
    save
    expect(response).to have_http_status(:bad_request)
    steps['question']['choices'] = { 'Yes' => 'missing' }
    save
    expect(response).to have_http_status(:bad_request)
    payload['secret'] = 'rejected'
    save
    expect(response).to have_http_status(:bad_request)
  end
end
