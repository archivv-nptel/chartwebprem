require 'rails_helper'

RSpec.describe 'Bulk actions contract and regression gate', type: :request do
  include ActiveJob::TestHelper

  let(:suite) { Chartwebprem::Batch3::F15CiQualitySuite }
  let(:account) { create(:account) }
  let(:actor) { create(:user, account: account, role: :administrator) }
  let(:headers) { actor.create_new_auth_token.merge('Idempotency-Key' => 'ci-1') }
  let(:schema) { suite::CONTRACT.schema }
  let(:input) { { schema_version: 1, candidate_schema: schema } }
  let(:records) { Chartwebprem::StateRecord.where(feature_id: 'operations.R21-F15', tenant_id: account.id) }

  around { |example| with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32)) { example.run } }

  def path(suffix = '', tenant = account, slug = 'ci-quality-suite')
    "/api/v2/chartwebprem/#{slug}/snapshots#{suffix}?account_id=#{tenant.id}"
  end

  def submit(data = input, auth = headers)
    post path, params: data, headers: auth, as: :json
  end

  def evaluate
    post path('/evaluate', account, 'automated-contract-load-regression-ci-suite'), params: input, headers: headers, as: :json
  end

  def publish_metrics(metrics)
    summary = ENV.fetch('GITHUB_STEP_SUMMARY', '')
    line = "Bulk actions gate measured #{metrics['samples']} checks with p95 #{metrics['p95_ms']} ms against #{metrics['limit_ms']} ms."
    RSpec.configuration.reporter.message(line)
    File.open(summary, 'a') { |file| file.puts(line) } if summary.present?
  end

  it 'executes the committed consumer interaction on the live provider including the background job' do
    interaction = suite::CONTRACT.pact
    ticket = create(:conversation, account: account, status: :open)
    outsider = create(:conversation, status: :open)
    request_body = interaction.dig('request', 'body').merge('ids' => [ticket.display_id])
    url = suite::CONTRACT::PATH.sub('{account_id}', account.id.to_s)
    perform_enqueued_jobs(only: BulkActionsJob) { post url, params: request_body, headers: headers, as: :json }
    expect(response.status).to eq(interaction.dig('response', 'status'))
    expect(ticket.reload.status).to eq('resolved')
    expect(outsider.reload.status).to eq('open')
  end

  it 'enforces membership again on a queued bulk job after revocation' do
    conversation = create(:conversation, account: account, status: :open)
    data = { type: 'Conversation', ids: [conversation.display_id], fields: { status: 'resolved' } }
    actor.account_users.find_by!(account: account).destroy!
    BulkActionsJob.perform_now(account: account, user: actor, params: data)
    expect(conversation.reload.status).to eq('open')
  end

  it 'returns an unavailable response without a write if rate limiting loses Redis' do
    allow(Redis::Alfred).to receive(:with).and_raise(Redis::BaseError, 'connection lost')
    submit
    expect(response).to have_http_status(:service_unavailable)
    expect(records).to be_empty
  end

  it 'rejects incompatible schema and never takes performance or identity evidence from an operator' do
    schema['properties'].delete('fields')
    schema['required'].delete('fields')
    evaluate
    expect(response).to have_http_status(:conflict)
    expect(response.parsed_body.fetch('changes')).to include('kind' => 'removed_field', 'path' => '$.fields')
    submit(input.merge(load_p95_ms: 0, idor_summary: { leaks: [] }))
    expect(response).to have_http_status(:bad_request)
    expect(records).to be_empty
  end

  it 'checks the real authenticated request path against a fixed latency budget' do
    samples = Array.new(25) do
      _, elapsed = Chartwebprem::RuntimePrimitives.measure_ms { evaluate }
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.fetch('compatible')).to be(true)
      elapsed
    end
    metrics = suite.measure(samples)
    publish_metrics(metrics)
    expect(metrics.fetch('within_budget')).to be(true)
  end

  it 'checks all directed cross-account pairs using seeded permutations of real fixture IDs' do
    tenants = [account, create(:account), create(:account), create(:account)]
    fixtures = tenants.map { |tenant| owner_fixture(tenant) }
    cases = fixtures.permutation(2).to_a.shuffle(random: Random.new(21))
    expect(cases.length).to eq(12)
    cases.each do |source, target|
      exercise_isolation(source, target)
    end
  end

  it 'audits replay, guards stale replacement and preserves usage on delete' do
    submit
    expect(response.parsed_body.dig('event', 'type')).to eq(suite::EVENT_TYPE)
    row = records.first!
    expect { submit }.not_to change(Chartwebprem::UsageLedger, :count)
    expect(response).to have_http_status(:ok)
    patch path("/#{row.id}"), params: input.merge(expected_version: 1), headers: headers, as: :json
    expect(response).to have_http_status(:ok)
    delete path("/#{row.id}"), params: { schema_version: 1, expected_version: 1 }, headers: headers, as: :json
    expect(response).to have_http_status(:conflict)
    expect do
      delete path("/#{row.id}"), params: { schema_version: 1, expected_version: 2 }, headers: headers, as: :json
    end.not_to change(Chartwebprem::UsageLedger, :count)
    expect(response).to have_http_status(:no_content)
  end

  it 'denies revoked accounts and never certifies degraded comparisons' do
    registry = Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new
    begin
      registry.set(account.id, true)
      evaluate
      expect(response).to have_http_status(:conflict)
      expect(response.parsed_body).to include('compatible' => false, 'degraded' => true)
    ensure
      registry.set(account.id, false)
    end
    actor.account_users.find_by!(account: account).update!(role: :agent)
    submit
    expect(response).to have_http_status(:forbidden)
  end

  it 'rolls back snapshots together with usage when an audit append fails' do
    submit
    with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32)) do
      expect { submit(input, headers.merge('Idempotency-Key' => 'second')) }.not_to change(Chartwebprem::UsageLedger, :count)
    end
    expect(records.count).to eq(1)
    expect(response).to have_http_status(:conflict)
  end

  def owner_fixture(tenant)
    user = create(:user, account: tenant, role: :administrator)
    auth = user.create_new_auth_token.merge('Idempotency-Key' => 'property-case')
    post path('', tenant), params: input, headers: auth, as: :json
    [tenant, auth, response.parsed_body.fetch('id')]
  end

  def exercise_isolation(source, target)
    tenant, auth, = source
    other, _, id = target
    get path("/#{id}", tenant), headers: auth
    expect(response).to have_http_status(:not_found)
    get path("/#{id}", other), headers: auth
    expect(response.status).to be_in([401, 403, 404])
    check_writes(tenant, auth, id)
  end

  def check_writes(tenant, auth, id)
    patch path("/#{id}", tenant), headers: auth, params: input.merge(expected_version: 1), as: :json
    expect(response).to have_http_status(:not_found)
    delete path("/#{id}", tenant), headers: auth, params: { schema_version: 1, expected_version: 1 }, as: :json
    expect(response).to have_http_status(:not_found)
    expect(Chartwebprem::StateRecord.find(id).version).to eq(1)
  end
end
