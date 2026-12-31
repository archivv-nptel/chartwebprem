require 'rails_helper'

RSpec.describe 'PDF export operations', type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:headers) { admin.create_new_auth_token.merge('Idempotency-Key' => 'first') }
  let(:base) { '/api/v2/chartwebprem/pdf-export/exports' }
  let(:path) { "#{base}?account_id=#{account.id}" }
  let(:url) { 'https://render.example.test/v1/pdf' }
  let(:job) { Chartwebprem::RenderReportJob }
  let(:body) do
    get path, headers: headers
    { schema_version: 1, brand: '#1345ad', proof: response.parsed_body.dig('snapshot', 'proof') }
  end

  around do |example|
    with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32), 'CHARTWEBPREM_R01_URL' => url,
                      'CHARTWEBPREM_R01_SECRET' => SecureRandom.hex(32)) { example.run }
  end

  def submit
    input = body
    post path, params: input, headers: headers, as: :json
    response.parsed_body.fetch('id')
  end

  def download(id, auth = headers)
    get "#{base}/#{id}/download?account_id=#{account.id}", headers: auth
  end

  def document
    pdf = "%PDF-1.4\n"
    refs = ['<< /Type /Catalog /Pages 2 0 R >>', '<< /Type /Pages /Count 1 /Kids [3 0 R] >>',
            '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Resources << >> >>']
    index = refs.each_with_index.map do |obj, i|
      at = pdf.bytesize
      pdf << "#{i + 1} 0 obj\n#{obj}\nendobj\n"
      format("%010d 00000 n \n", at)
    end
    offset = pdf.bytesize
    pdf << "xref\n0 4\n0000000000 65535 f \n#{index.join}trailer\n<< /Size 4 /Root 1 0 R >>\nstartxref\n#{offset}\n%%EOF\n"
  end

  it 'deduplicates a render and delivers the decrypted file only to the originating user until expiry' do
    provider = stub_request(:post, url).to_return(body: document, headers: { 'Content-Type' => 'application/pdf' })
    id = submit
    expect(submit).to eq(id)
    2.times { job.perform_now(account.id, id) }
    expect(provider).to have_been_requested.once
    download(id)
    expect(response.body).to eq(document)
    expect(response.headers['Cache-Control']).to include('no-store')
    download(id, create(:user, account: account, role: :administrator).create_new_auth_token)
    expect(response).to have_http_status(:not_found)
    travel 61.minutes do
      job.perform_now(account.id, id)
      download(id)
      expect(response).to have_http_status(:not_found)
      expect(Chartwebprem::StateRecord.find(id).payload).not_to have_key('blob')
    end
  end

  it 'does not store a malformed response, retries the same request and protects bytes against modification' do
    stub_request(:post, url).to_return({ body: 'invalid', headers: { 'Content-Type' => 'application/pdf' } },
                                       { body: document, headers: { 'Content-Type' => 'application/pdf' } })
    id = submit
    expect { job.perform_now(account.id, id) }.to raise_error(Chartwebprem::RuntimePrimitives::CircuitOpenError)
    download(id)
    expect(response).to have_http_status(:not_found)
    job.perform_now(account.id, id)
    row = Chartwebprem::StateRecord.find(id)
    expect(row.payload.to_json).not_to include('%PDF')
    row.update!(payload: row.payload.merge('checksum' => 'invalid'))
    download(id)
    expect(response).to have_http_status(:conflict)
  end

  it 'rejects raw input, unauthorized accounts and revoked creators' do
    input = body.merge(html: '<script>')
    post path, params: input, headers: headers, as: :json
    expect(response).to have_http_status(:bad_request)
    get "#{base}?account_id=#{create(:account).id}", headers: headers
    expect(response).to have_http_status(:unauthorized).or have_http_status(:forbidden)
    id = submit
    admin.account_users.find_by!(account: account).update!(role: :agent)
    job.perform_now(account.id, id)
    expect(Chartwebprem::StateRecord.find(id).payload['phase']).to eq('expired')
    download(id)
    expect(response).to have_http_status(:forbidden)
  end
end
