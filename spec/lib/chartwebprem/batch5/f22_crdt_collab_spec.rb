require 'rails_helper'

RSpec.describe Chartwebprem::Batch5::F22CrdtCollab do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:conversation) { create(:conversation, account: account) }
  let(:service) { described_class.new(account: account, user: admin, display_id: conversation.display_id) }
  let(:secret) { SecureRandom.hex(32) }
  let(:snapshot) { Base64.strict_encode64("\x00\x00") }

  around do |example|
    with_modified_env('CHARTWEBPREM_R11_WS_URL' => 'wss://collab.example.test/hub', 'CHARTWEBPREM_R11_TICKET_SECRET' => secret,
                      'CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32)) { example.run }
  end

  it 'issues a scoped document ticket that has no public send grant and expires in one minute' do
    data = service.session
    claims = JWT.decode(data.fetch(:ticket), secret, true, algorithm: 'HS256', aud: 'r11', verify_aud: true).first
    expect(claims['exp'] - claims['iat']).to eq(60)
    expect(claims['room']).to eq("r21-#{account.id}-#{conversation.id}-public")
    expect(claims['scope']).to eq(%w[sync awareness])
    expect(data[:url]).to end_with(claims['room'])
  end

  it 'persists an authenticated checkpoint with retry, optimistic locking and editor isolation' do
    expect(service.save(snapshot, 0)).to include(version: 1, replayed: false)
    expect(service.save(snapshot, 0)).to include(replayed: true)
    expect { service.save('AQI=', 0) }.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)
    expect(service.session[:checkpoint]).to eq(snapshot)
    other = create(:user, account: account, role: :administrator)
    peer = described_class.new(account: account, user: other, display_id: conversation.display_id)
    expect(peer.session[:checkpoint]).to be_nil
    expect(Chartwebprem::StateRecord.last.payload['alg']).to eq('AES-256-GCM')
  end

  it 'rejects malformed updates and unsafe endpoints' do
    expect { service.save('!!!', 0) }.to raise_error(Chartwebprem::RuntimePrimitives::ValidationError)
    with_modified_env('CHARTWEBPREM_R11_WS_URL' => 'ws://untrusted.example') do
      expect { service.session }.to raise_error(Chartwebprem::RuntimePrimitives::CircuitOpenError)
    end
  end
end
