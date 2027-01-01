require 'rails_helper'

RSpec.describe Chartwebprem::Batch5::F23EmbeddedAnalytics do
  let(:account) { create(:account) }
  let(:user) { create(:user, account: account, role: :administrator) }
  let(:repo) do
    Chartwebprem::Persistence::DomainRepository.new(account: account, user: user, feature: described_class::FEATURE_ID,
                                                    signing_secret: Chartwebprem::CompositionRoot.signing_secret!)
  end
  let(:service) { described_class.new(account: account, user: user, repo: repo) }
  let(:key) { OpenSSL::PKey::RSA.generate(2048) }
  let(:proof) { service.index[:snapshot][:proof] }

  around do |example|
    with_modified_env('CHARTWEBPREM_SIGNING_SECRET' => SecureRandom.hex(32), 'CHARTWEBPREM_R37_KEY_ID' => 'test-key',
                      'CHARTWEBPREM_R37_URL' => 'https://embed.example.test/reader',
                      'CHARTWEBPREM_R37_PRIVATE_KEY' => key.to_pem) { example.run }
  end

  it 'signs only the authenticated tenant and the exact report using an expiring RS256 grant' do
    grant = service.embed(proof)
    verify = -> { JWT.decode(grant[:token], key.public_key, true, algorithm: 'RS256', aud: 'r37', verify_aud: true) }
    claims, header = verify.call
    expect(header['kid']).to eq('test-key')
    expect(claims).to include('tenant_id' => account.id, 'scope' => 'dashboard:read', 'digest' => grant[:digest])
    travel 61.seconds do
      expect { verify.call }.to raise_error(JWT::ExpiredSignature)
    end
  end

  it 'refreshes a due schedule once and revokes it after membership changes' do
    row = service.schedule('daily', 'daily-key')
    travel 2.days do
      2.times { Chartwebprem::RefreshReportsJob.perform_now }
      expect(service.index[:items].sole[:version]).to eq(2)
    end
    user.account_users.find_by!(account: account).update!(role: :agent)
    Chartwebprem::RefreshReportsJob.perform_now
    stored = Chartwebprem::StateRecord.find(row[:id])
    expect(stored.status).to eq('revoked')
    expect(stored.payload).not_to have_key('report')
  end
end
