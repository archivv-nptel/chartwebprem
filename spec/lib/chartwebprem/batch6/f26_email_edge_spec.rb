# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'R25 email edge and inbound replies', type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:ticket) { create(:conversation, account: account).reload }
  let(:headers) { admin.create_new_auth_token.merge('Idempotency-Key' => 'letter-1') }
  let(:params) { { schema_version: 1, conversation_id: ticket.display_id, message_text: 'Your café booking' } }
  let(:secret) { SecureRandom.hex(32) }
  let(:endpoint) { 'https://r25.example.test/v1/dispatch' }
  let(:contract) { 'contracts.download.rpc.v1' }
  let(:delivery) { enqueue }
  let(:id) { delivery.fetch('id') }
  let(:provider) { stub_request(:post, endpoint) }
  let(:sent) { {} }
  let(:reply) do
    { schema_version: 1, contract: contract, tenant_id: account.id, delivery_id: id, receipt_id: 'rcpt-12',
      reply_token: sent.fetch('reply_token'), sender_email: ticket.contact.email, message_id: '<letter-2@example.test>',
      message_text: 'Thanks for the update!', auto_submitted: 'no' }
  end

  around do |example|
    with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32),
                      'CHARTWEBPREM_R25_URL' => endpoint, 'CHARTWEBPREM_R25_ENABLED' => 'true',
                      "CHARTWEBPREM_R25_SECRET_#{account.id}" => secret,
                      "CHARTWEBPREM_R25_DOMAIN_#{account.id}" => 'mail.example.test') { example.run }
  end

  def path(suffix = '', tenant = account, slug = 'email-edge')
    "/api/v2/chartwebprem/#{slug}/deliveries#{suffix}?account_id=#{tenant.id}"
  end

  def enqueue
    post path('', account, 'r25-branded-email-edge-inbound-reply-pipe'), params: params, headers: headers, as: :json
    expect(response).to have_http_status(:created)
    response.parsed_body
  end

  def sign(channel, body, stamp = Time.current.to_i.to_s)
    digest = OpenSSL::HMAC.hexdigest('SHA256', secret, JSON.generate([channel, stamp, body]))
    { 'X-R25-Signature' => digest, 'X-R25-Timestamp' => stamp, 'Content-Type' => 'application/json' }
  end

  def verify_dispatch(req)
    sent.merge!(JSON.parse(req.body))
    expect(req.headers['Idempotency-Key']).to eq(id)
    expect(req.headers).to include(sign('dispatch', req.body, req.headers['X-R25-Timestamp']))
    verify_envelope
  end

  def verify_envelope
    expect(sent).to include('tenant_id' => account.id, 'delivery_id' => id, 'recipient_email' => ticket.contact.email.downcase,
                            'contract' => contract, 'message_text' => params[:message_text], 'dkim' => true, 'mta_sts' => 'enforce')
  end

  def receipt(req)
    verify_dispatch(req)
    body = { contract: contract, tenant_id: account.id, delivery_id: id, receipt_id: 'rcpt-12', status: 'delivered',
             dkim: 'signed', mta_sts: 'enforce' }.to_json
    { status: 200, headers: sign('receipt', body), body: body }
  end

  def deliver
    provider.to_return { |req| receipt(req) }
    Chartwebprem::EmailDeliveryJob.perform_now(account.id, id)
  end

  def receive_mail(data = reply, channel = 'webhook', signature = nil)
    body = data.to_json
    post "/api/v2/chartwebprem/email-edge/replies/#{channel}", params: body, headers: signature || sign(channel, body)
  end

  it 'queues a protected delivery and replays it without another delivery ID or leaking the content' do
    expect(delivery).to include('status' => 'queued', 'version' => 1)
    expect(response.headers['Cache-Control']).to include('no-store')
    expect(response.body).not_to include(params[:message_text], ticket.contact.email, 'envelope', 'reply_token')
    record = Chartwebprem::StateRecord.find(id)
    expect(record.payload.to_json).not_to include(params[:message_text], ticket.contact.email)
    post path, params: params, headers: headers, as: :json
    expect(response.parsed_body).to include('id' => id, 'replayed' => true)
    post path, params: params.merge(message_text: 'changed'), headers: headers, as: :json
    expect(response).to have_http_status(:conflict)
    expect(a_request(:post, endpoint)).not_to have_been_made
  end

  it 'appends one incoming message across webhook and mailbox retries' do
    deliver
    expect { receive_mail }.to change { ticket.messages.incoming.count }.by(1)
    message = ticket.messages.incoming.last
    expect(message).to have_attributes(sender: ticket.contact, inbox: ticket.inbox, content: reply[:message_text])
    expect(response.parsed_body).to eq('message_id' => message.id, 'replayed' => false)
    receive_mail(reply.merge(message_id: 'letter-2@example.test'), 'mailbox')
    expect(response.parsed_body).to eq('message_id' => message.id, 'replayed' => true)
    receive_mail(reply.merge(message_text: 'mutated'))
    expect(response).to have_http_status(:conflict)
    expect(ticket.messages.incoming.count).to eq(1)
    expect(ticket.messages.outgoing).to be_empty
  end

  it 'never resends a delivered message and counts only the first receipt' do
    deliver
    Chartwebprem::EmailDeliveryJob.perform_now(account.id, id)
    expect(a_request(:post, endpoint)).to have_been_made.once
    receive_mail
    receive_mail(reply, 'mailbox')
    get path("/#{id}"), headers: headers
    expect(response.parsed_body).to include('status' => 'delivered', 'reply_count' => 1)
  end

  it 'rejects a forged, cross-channel, expired or misdirected receipt and suppresses automatic messages' do
    deliver
    receive_mail(reply, 'mailbox', sign('webhook', reply.to_json))
    expect(response).to have_http_status(:not_found)
    receive_mail(reply, 'webhook', sign('webhook', reply.to_json, 6.minutes.ago.to_i.to_s))
    expect(response).to have_http_status(:not_found)
    [{ reply_token: '0' * 64 }, { receipt_id: 'other' }, { sender_email: 'other@example.net' }].each do |bad|
      receive_mail(reply.merge(bad))
      expect(response).to have_http_status(:not_found)
    end
    receive_mail(reply.merge(auto_submitted: 'auto-replied'))
    expect(response.parsed_body).to eq('suppressed' => true)
    receive_mail(reply.except(:auto_submitted))
    expect(response).to have_http_status(:bad_request)
    expect(ticket.messages).to be_empty
  end

  it 'prevents IDOR even for a user administering both accounts' do
    other = create(:account)
    create(:account_user, account: other, user: admin, role: :administrator)
    with_modified_env("CHARTWEBPREM_R25_DOMAIN_#{other.id}" => 'mail.example.test', "CHARTWEBPREM_R25_SECRET_#{other.id}" => secret) do
      get path("/#{id}", other), headers: headers
      expect(response).to have_http_status(:not_found)
      post path('', other), params: params, headers: headers, as: :json
      expect(response).to have_http_status(:not_found)
      deliver
      receive_mail(reply.merge(tenant_id: other.id))
      expect(response).to have_http_status(:not_found)
      expect(ticket.messages).to be_empty
    end
  end

  it 'refuses overridden recipients, oversized messages and unversioned input' do
    [params.merge(recipient_email: 'other@example.net'), params.merge(message_text: 'x' * 32_769),
     params.merge(conversation_id: '1'), params.except(:schema_version)].each do |bad|
      post path, params: bad, headers: headers, as: :json
      expect(response).to have_http_status(:bad_request)
    end
    agent = create(:user, account: account, role: :agent)
    get path, headers: agent.create_new_auth_token
    expect(response).to have_http_status(:forbidden)
  end

  it 'fails closed if the sender loses membership or the recipient changes after enqueue' do
    original = id
    ticket.contact.update!(email: 'changed@example.net')
    Chartwebprem::EmailDeliveryJob.perform_now(account.id, original)
    account.account_users.find_by!(user: admin).destroy!
    Chartwebprem::EmailDeliveryJob.perform_now(account.id, original)
    get path, headers: headers
    expect(response).not_to have_http_status(:ok)
    expect(a_request(:post, endpoint)).not_to have_been_made
  end

  it 'does not trust a status code without a signed receipt and allows a versioned retry' do
    provider.to_return(status: 200, body: '{"status":"delivered"}')
    Chartwebprem::EmailDeliveryJob.perform_now(account.id, id)
    get path("/#{id}"), headers: headers
    expect(response.parsed_body).to include('status' => 'deferred', 'version' => 2)
    changes = { schema_version: 1, action_type: 'retry', expected_version: 1 }
    patch path("/#{id}"), params: changes, headers: headers, as: :json
    expect(response).to have_http_status(:conflict)
    patch path("/#{id}"), params: changes.merge(expected_version: 2), headers: headers, as: :json
    expect(response).to have_http_status(:accepted)
    stub_request(:post, endpoint).to_return { |req| receipt(req) }
    Chartwebprem::EmailDeliveryJob.perform_now(account.id, id)
    expect(Chartwebprem::StateRecord.find(id).payload).not_to have_key('envelope')
    get path("/#{id}"), headers: headers
    expect(response.parsed_body).to include('status' => 'delivered', 'version' => 3)
  end

  it 'retains a durable delivery when the Redis enqueue fails and can recover using the same key' do
    allow(Chartwebprem::EmailDeliveryJob).to receive(:perform_later).and_raise(Redis::BaseError)
    expect(delivery).to include('recovery_required' => true)
    allow(Chartwebprem::EmailDeliveryJob).to receive(:perform_later).and_call_original
    expect { post path, params: params, headers: headers, as: :json }
      .to have_enqueued_job(Chartwebprem::EmailDeliveryJob).with(account.id, id)
    deliver
    expect(Chartwebprem::StateRecord.find(id).payload['status']).to eq('delivered')
  end

  it 'rolls back an append if the PostgreSQL receipt cannot commit' do
    deliver
    allow(Chartwebprem::UsageLedger).to receive(:create!).and_raise(ActiveRecord::RecordNotUnique)
    receive_mail
    expect(response).to have_http_status(:conflict)
    expect(ticket.messages.reload).to be_empty
    expect(Chartwebprem::StateRecord.where(tenant_id: account.id, feature_id: 'operations.R21-F26.inbound')).not_to exist
  end

  it 'measures durable enqueue on the real tenant, audit log and test job queue' do
    repo = Chartwebprem::Persistence::DomainRepository.new(account: account, user: admin, feature: 'R21-F26',
                                                           signing_secret: Chartwebprem::CompositionRoot.signing_secret!)
    service = Chartwebprem::CompositionRoot.build_email_edge(repo: repo, account: account, user: admin)
    number = ticket.display_id
    samples = Array.new(25) do |index|
      Benchmark.realtime { service.enqueue(number, 'Booking update', "benchmark-#{index}") } * 1000
    end
    p95 = samples.sort.fetch(23)
    RSpec.configuration.reporter.message("R25 enqueue p95 #{p95.round(3)} ms across 25 deliveries")
    expect(p95).to be < 120
    expect(service.list.size).to eq(25)
  end

  it 'keeps a client rejection recoverable without scheduling automatic resends' do
    provider.to_return(status: 422)
    original = id
    clear_enqueued_jobs
    expect { Chartwebprem::EmailDeliveryJob.perform_now(account.id, original) }.not_to have_enqueued_job(Chartwebprem::EmailDeliveryJob)
    expect(Chartwebprem::StateRecord.find(original).payload.fetch('status')).to eq('deferred')
  end

  it 'limits health checks to one per tenant during a relay outage' do
    breaker = Chartwebprem::RuntimePrimitives::TenantCircuitBreaker.new
    5.times { breaker.record_failure("r25:#{account.id}") }
    probe = stub_request(:get, 'https://r25.example.test/healthz').to_return(status: 503)
    2.times { Chartwebprem::EmailDeliveryJob.perform_now(account.id, id) }
    expect(probe).to have_been_requested.once
    expect(a_request(:post, endpoint)).not_to have_been_made
    expect(Chartwebprem::StateRecord.find(id).payload.fetch('status')).to eq('deferred')
  end

  it 'provides manual fallback when the relay is disabled' do
    with_modified_env('CHARTWEBPREM_R25_ENABLED' => 'false') do
      post path, params: params, headers: headers, as: :json
      expect(response).to have_http_status(:service_unavailable)
      expect(response.parsed_body['fallback']).to eq('manual')
    end
  end
end
