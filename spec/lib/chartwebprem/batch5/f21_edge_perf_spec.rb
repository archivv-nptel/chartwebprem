require 'rails_helper'

RSpec.describe Chartwebprem::Batch5::F21EdgePerf do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:portal) { create(:portal, account: account) }
  let(:repo) do
    Chartwebprem::Persistence::DomainRepository.new(account: account, user: admin, feature: described_class::FEATURE_ID,
                                                    signing_secret: SecureRandom.hex(32))
  end
  let(:service) { described_class.new(account: account, user: admin, repo: repo) }
  let(:errors) { Chartwebprem::RuntimePrimitives }

  it 'limits the workload to small published articles in an active portal' do
    create(:article, portal: portal, status: :draft)
    create(:article, portal: portal, content: 'x' * (described_class::MAX_BYTES + 1))
    target = create(:article, portal: portal)
    expect(service.dashboard[:articles].pluck(:id)).to eq([target.id])
    portal.update!(archived: true)
    expect(service.dashboard[:articles]).to be_empty
  end

  it 'rejects a reused key for another article and malformed stream cursors' do
    create_list(:article, 2, portal: portal)
    first, second = service.dashboard[:articles]
    result = service.run(first[:id], first[:version], 'repeat')
    expect(result[:payload]['samples']).to eq(20)
    expect { service.run(second[:id], second[:version], 'repeat') }.to raise_error(errors::ConflictError)
    expect { service.stream('-9') }.to raise_error(errors::ValidationError)
    expect(service.stream('1')).to be_empty
    expect(service.dashboard[:items].size).to eq(1)
  end

  it 'keeps history readable after the switch is disabled while denying new measurements' do
    article = create(:article, portal: portal)
    version = service.dashboard[:articles].sole[:version]
    service.run(article.id, version, 'first')
    with_modified_env('CHARTWEBPREM_ARTICLE_CACHE' => 'false') do
      expect(service.dashboard[:disabled]).to be(true)
      expect(service.dashboard[:items].size).to eq(1)
      expect { service.run(article.id, version, 'next') }.to raise_error(errors::CircuitOpenError)
    end
  end
end
