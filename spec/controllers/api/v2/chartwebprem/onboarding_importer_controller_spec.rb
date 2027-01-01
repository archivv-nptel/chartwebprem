require 'rails_helper'

RSpec.describe 'Onboarding import API', type: :request do
  include ActiveJob::TestHelper

  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:headers) { admin.create_new_auth_token.merge('Idempotency-Key' => 'import-1') }
  let(:inbox) { create(:inbox, account: account, channel: create(:channel_widget, account: account)) }
  let(:base) { { schema_version: 1, template_key: 'saas_support', inbox_id: inbox.id } }
  let(:rows) { Array.new(23) { |i| { name: "Name #{i}", email: "customer-#{i}@example.org", external_id: "external-#{i}" } } }
  let(:data) { base.merge(format: 'json', content: rows.to_json) }
  let(:job) { Chartwebprem::ImportContactsJob }
  let(:id) { submit(data) }
  let(:record) { Chartwebprem::StateRecord.find(id) }

  around { |example| with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32)) { example.run } }

  def path(suffix = '', tenant = account, slug = 'onboarding-importer')
    "/api/v2/chartwebprem/#{slug}/imports#{suffix}?account_id=#{tenant.id}"
  end

  def submit(payload)
    post path('', account, 'zero-friction-importer-interactive-templates'), params: payload, headers: headers, as: :json
    expect(response).to have_http_status(:created)
    expect(response.parsed_body.dig('event', 'type')).to eq(Chartwebprem::Batch4::F19OnboardingImporter::EVENT_TYPE)
    response.parsed_body.dig('record', 'id')
  end

  def advance(key, version, command = 'start')
    patch path("/#{key}"), params: { schema_version: 1, expected_version: version, command: command }, headers: headers, as: :json
  end

  it 'previews and encrypts rows, rejects duplicate submissions with different content and charges once' do
    post path('/dry_run'), params: data, headers: headers, as: :json
    expect(response.parsed_body['valid_count']).to eq(23)
    expect(account.contacts).to be_empty
    expect(record.payload.to_json).not_to include('customer-0')
    post path, params: data, headers: headers, as: :json
    expect(response.parsed_body['replayed']).to be(true)
    expect(response.body).not_to include('upload', 'example.org')
    post path, params: data.merge(content: rows.take(1).to_json), headers: headers, as: :json
    expect(response).to have_http_status(:conflict)
    expect(Chartwebprem::UsageLedger.where(feature_id: 'operations.R21-F19').count).to eq(1)
  end

  it 'pauses after a committed chunk, ignores delayed jobs and resumes without duplicate contacts or links' do
    advance(id, 1)
    job.perform_now(account.id, admin.id, id, 2)
    expect(record.reload.payload['cursor']).to eq(20)
    advance(id, 3, 'pause')
    job.perform_now(account.id, admin.id, id, 3)
    expect(account.contacts.count).to eq(20)
    advance(id, 3)
    expect(response).to have_http_status(:conflict)
    perform_enqueued_jobs(only: job) { advance(id, 4) }
    expect(record.reload.payload).to include('stage' => 'imported', 'cursor' => 23)
    expect(record.payload).not_to have_key('upload')
    expect(account.contacts.count).to eq(23)
    expect(inbox.contact_inboxes.count).to eq(23)
  end

  it 'keeps live contacts after discarding a completed checkpoint' do
    perform_enqueued_jobs(only: job) { advance(id, 1) }
    expect(record.reload.payload['stage']).to eq('imported')
    delete path("/#{id}"), params: { schema_version: 1, expected_version: 4 }, headers: headers, as: :json
    expect(response).to have_http_status(:no_content)
    expect(account.contacts.count).to eq(23)
  end

  it 'reverses only sample data and refuses a changed version' do
    existing = create(:contact, account: account)
    sample_id = submit(base.merge(sample: true))
    perform_enqueued_jobs(only: job) { advance(sample_id, 1) }
    expect(account.contacts.count).to eq(3)
    delete path("/#{sample_id}"), params: { schema_version: 1, expected_version: 1 }, headers: headers, as: :json
    expect(response).to have_http_status(:conflict)
    delete path("/#{sample_id}"), params: { schema_version: 1, expected_version: 3 }, headers: headers, as: :json
    expect(response).to have_http_status(:no_content)
    expect(account.contacts.reload).to contain_exactly(existing)
  end

  it 'denies other accounts, actor spoofing and revoked operators' do
    other = create(:account)
    create(:account_user, account: other, user: admin, role: :administrator)
    get path("/#{id}", other), headers: headers
    expect(response).to have_http_status(:not_found)
    post path, params: data.merge(actor_id: admin.id), headers: headers, as: :json
    expect(response).to have_http_status(:bad_request)
    advance(id, 1)
    admin.account_users.find_by!(account: account).destroy!
    job.perform_now(account.id, admin.id, id, 2)
    expect(account.contacts).to be_empty
  end

  it 'rejects invalid rows before creating any receipts and returns unavailable on Redis failure' do
    post path, params: data.merge(content: [{}].to_json), headers: headers, as: :json
    expect(response).to have_http_status(:bad_request)
    allow(Redis::Alfred).to receive(:with).and_raise(Redis::BaseError, 'offline')
    post path, params: data, headers: headers, as: :json
    expect(response).to have_http_status(:service_unavailable)
    expect(Chartwebprem::StateRecord.where(feature_id: 'operations.R21-F19')).to be_empty
  end

  it 'recovers a lost enqueue and deduplicates overlapping scheduled dispatches' do
    advance(id, 1)
    clear_enqueued_jobs
    record.update!(updated_at: 3.minutes.ago)
    recovery = Chartwebprem::RecoverImportsJob
    expect { 2.times { recovery.perform_now } }.to have_enqueued_job(job).exactly(2).times
    perform_enqueued_jobs(only: job)
    expect(record.reload.payload).to include('stage' => 'running', 'cursor' => 20)
    expect(job).to have_been_enqueued.with(account.id, admin.id, id, 3).once
    perform_enqueued_jobs(only: job)
    expect(record.reload.payload).to include('stage' => 'imported', 'cursor' => 23)
    expect(account.contacts.count).to eq(23)
    expect(inbox.contact_inboxes.count).to eq(23)
    expect { recovery.perform_now }.not_to have_enqueued_job(job)
  end

  it 'never dispatches a stale import on behalf of a former administrator' do
    advance(id, 1)
    clear_enqueued_jobs
    record.update!(updated_at: 3.minutes.ago)
    admin.account_users.find_by!(account: account).destroy!
    expect { Chartwebprem::RecoverImportsJob.perform_now }.not_to have_enqueued_job(job)
    expect(account.contacts).to be_empty
  end
end
