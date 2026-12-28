require 'rails_helper'

RSpec.describe Chartwebprem::InboxStream, type: :request do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:headers) { admin.create_new_auth_token }
  let(:path) { "/api/v2/chartwebprem/omnichannel/messages?account_id=#{account.id}" }
  let(:attrs) { { schema_version: 1, body: 'hello', channel: 'whatsapp', expected_sha256: Digest::SHA256.hexdigest('hello') } }
  let(:ticket) do
    post path.sub('messages?', 'messages/ticket?'), params: { schema_version: 1 }, headers: headers, as: :json
    response.parsed_body.fetch('ticket')
  end
  let(:call) { Struct.new(:metadata).new({ 'authorization' => "Bearer #{ticket}" }) }
  let(:packet) { Google::Protobuf::BytesValue.new(value: attrs.merge(idempotency_key: 'wa-1').to_json) }
  let(:stream) { described_class.new }

  around { |example| with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32)) { example.run } }

  it 'acknowledges frames lazily and shares the REST replay ledger' do
    events = stream.ingest([packet, packet], call).map { |frame| JSON.parse(frame.value) }.to_a
    expect(events.map { |event| event.dig('data', 'action') }).to eq(%w[ingested replayed])
    post path, params: attrs, headers: headers.merge('Idempotency-Key' => 'wa-1'), as: :json
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body['id']).to eq(events.first.dig('data', 'id'))
    expect(Chartwebprem::UsageLedger.count).to eq(1)
  end

  it 'rejects corrupt data and rechecks access for the next frame' do
    bad = Google::Protobuf::BytesValue.new(value: attrs.merge(body: 'different', idempotency_key: 'bad').to_json)
    expect { stream.ingest([bad], call).first }.to raise_error(GRPC::InvalidArgument)
    account.account_users.find_by!(user_id: admin.id).update!(role: :agent)
    expect { stream.ingest([packet], call).first }.to raise_error(GRPC::PermissionDenied)
    expect(Chartwebprem::UsageLedger.count).to eq(0)
  end
end
