# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Attachment OCR', type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:headers) { admin.create_new_auth_token.merge('Idempotency-Key' => 'file-1') }
  let(:ticket) { create(:conversation, account: account) }
  let(:file) { create(:message, :with_attachment, account: account, conversation: ticket, inbox: ticket.inbox).attachments.first }
  let(:payload) { { schema_version: 1, attachment_id: file.id } }
  let(:scan_url) { 'https://scanner.example.test/quarantine' }
  let(:ocr_url) { 'https://reader.example.test/extract' }
  let(:word) { { text: 'Invoice', page: 1, bbox: [0, 0, 0.5, 0.5] } }

  around do |example|
    with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32), 'CHARTWEBPREM_OCR_ENABLED' => 'true',
                      'CHARTWEBPREM_R43_URL' => scan_url, 'CHARTWEBPREM_R34_URL' => ocr_url,
                      "CHARTWEBPREM_R43_TOKEN_#{account.id}" => SecureRandom.hex(32),
                      "CHARTWEBPREM_R34_TOKEN_#{account.id}" => SecureRandom.hex(32)) { example.run }
  end

  def path(suffix = '', slug = 'neural-ocr')
    "/api/v2/chartwebprem/#{slug}/jobs#{suffix}?account_id=#{account.id}"
  end

  def submit(data = payload)
    post path('', 'r34-neural-ocr-r43-attachment-ingestion'), params: data, headers: headers, as: :json
  end

  def scanner(verdict = 'clean')
    stub_request(:post, scan_url).to_return do |request|
      params = JSON.parse(request.body).slice('tenant_id', 'sha256', 'contract')
      { body: JSON.generate(params.merge(verdict: verdict, reference: 'safe-file', pages: 1)), headers: { 'Content-Type' => 'application/json' } }
    end
  end

  def reader(words = [word], scores = [0.98])
    stub_request(:post, ocr_url).to_return do |request|
      input = JSON.parse(request.body)
      expect(input).not_to have_key('content')
      result = input.merge(confidence: scores.shift, words: words, rows: [%w[Item Price], %w[Pen 5]])
      { body: JSON.generate(result), headers: { 'Content-Type' => 'application/json' } }
    end
  end

  it 'escalates low confidence, persists encrypted results and returns normalized words and Markdown' do
    scanner
    reader([word], [0.6, 0.5, 0.4, 0.92])
    submit
    expect(response).to have_http_status(:created)
    id = response.parsed_body.fetch('id')
    expect(Chartwebprem::StateRecord.find(id).payload.to_json).not_to include('Invoice')
    get path("/#{id}"), headers: headers
    expect(response.parsed_body['engine']).to eq('minicpm_v_vision')
    expect(response.parsed_body.dig('result', 'words', 0, 'text')).to eq('Invoice')
    expect(response.parsed_body.dig('result', 'markdown')).to include('| Pen | 5 |')
    expect(response.headers['Cache-Control']).to include('no-store')
  end

  it 'refuses a quarantined source without sending bytes to extraction' do
    scanner('infected')
    submit
    expect(response).to have_http_status(:bad_request)
    expect(a_request(:post, ocr_url)).not_to have_been_made
  end

  it 'bounds file size before download or scan' do
    file.file.blob.update!(byte_size: 6.megabytes)
    submit
    expect(response).to have_http_status(:bad_request)
    expect(a_request(:post, scan_url)).not_to have_been_made
  end

  it 'rejects cross-tenant and forged data' do
    submit(payload.merge(confidence: 1))
    expect(response).to have_http_status(:bad_request)
    other = create(:account)
    post "/api/v2/chartwebprem/neural-ocr/jobs?account_id=#{other.id}",
         params: payload, headers: create(:user, account: other, role: :administrator).create_new_auth_token.merge('Idempotency-Key' => 'other'),
         as: :json
    expect(response).to have_http_status(:not_found)
  end

  it 'does not index invalid coordinates' do
    scanner
    reader([word.merge(bbox: [0, 0, 3, 1])])
    submit
    expect(response).to have_http_status(:service_unavailable)
  end

  it 'retries a timeout without a second index write and rejects a stale delete' do
    scanner
    stub_request(:post, ocr_url).to_timeout
    submit
    expect(response).to have_http_status(:service_unavailable)
    reader
    submit
    id = response.parsed_body.fetch('id')
    submit
    expect(response.parsed_body).to include('id' => id, 'replayed' => true)
    get path, headers: headers
    expect(response.parsed_body.fetch('items').size).to eq(1)
    delete path("/#{id}"), headers: headers, params: { schema_version: 1, expected_version: 8 }, as: :json
    expect(response).to have_http_status(:conflict)
    delete path("/#{id}"), headers: headers, params: { schema_version: 1, expected_version: 1 }, as: :json
    expect(response).to have_http_status(:no_content)
  end
end
