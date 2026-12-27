require 'rails_helper'

RSpec.describe 'Help Center search withdrawal', type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:portal) { create(:portal, account: account) }
  let(:events) { Chartwebprem::OutboxEvent.where(tenant_id: account.id, feature_id: 'R21-F68') }
  let(:headers) { { 'Authorization' => "Bearer #{admin.access_token.token}" } }
  let(:path) { '/api/v2/chartwebprem/geo-help-center/indexes/R24/changes' }
  let(:scope) { "?account_id=#{account.id}" }
  let(:setting) do
    Chartwebprem::StateRecord.create!(tenant_id: account.id, feature_id: 'R21-F68', entity_key: "portal.#{portal.id}",
                                      created_by: admin.id, payload: { publish: true })
  end

  before { account.enable_features!('api_and_webhooks') }

  around do |example|
    with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32), 'CHARTWEBPREM_R24_INDEX_USER_ID' => admin.id.to_s) { example.run }
  end

  it 'never publishes article text and rolls back index changes with the article' do
    item = create(:article, account: account, portal: portal)
    expect(events).to be_empty
    expect { setting }.to change(events, :count).by(2)
    Article.transaction do
      item.update!(title: 'Confidential content')
      expect(events.count).to eq(4)
      raise ActiveRecord::Rollback
    end
    expect(events.count).to eq(2)
    item.update!(status: :draft)
    expect(events.count).to eq(4)
    expect(events.pluck(:payload).flat_map(&:keys).uniq).to match_array(%w[portal_id destination])
  end

  it 'requires the bound token and never lets a search worker acknowledge a cache event' do
    setting
    get path + scope, headers: admin.create_new_auth_token
    expect(response).to have_http_status(:forbidden)
    get path + scope, headers: headers
    expect(response.parsed_body['items'].sole).to include('action' => 'replace', 'slug' => portal.slug)
    cache = events.detect { |row| row.payload['destination'] == 'R05' }
    post "#{path}/#{cache.id}/acknowledge#{scope}", headers: headers
    expect(response).to have_http_status(:not_found)
    expect(cache.reload.status).to eq('pending')
  end

  it 'rechecks opt-out on delayed delivery and accepts a repeated receipt only once' do
    setting.destroy!
    get path + scope, headers: headers
    items = response.parsed_body.fetch('items')
    expect(items.size).to eq(2)
    expect(items).to all(include('action' => 'withdraw', 'slug' => nil))
    event = events.find(items.first.fetch('id'))
    receipts = Array.new(2) do
      post "#{path}/#{event.id}/acknowledge#{scope}", headers: headers
      response.parsed_body.fetch('acknowledged_at')
    end
    expect(receipts.uniq.size).to eq(1)
    expect(event.reload.attempts).to eq(1)
    get path + scope, headers: headers
    expect(response.parsed_body.fetch('items').size).to eq(1)
  end
end
