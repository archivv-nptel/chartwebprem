require 'rails_helper'

RSpec.describe ChatwootHub do
  describe '.base_url' do
    it 'uses the static hub url outside development for enterprise edition' do
      with_modified_env CHATWOOT_HUB_URL: 'https://custom.example.com' do
        allow(Rails).to receive(:env).and_return(ActiveSupport::StringInquirer.new('production'))

        expect(described_class.base_url).to eq('https://hub.2.chatwoot.com')
      end
    end

    it 'uses CHATWOOT_HUB_URL in development for enterprise edition' do
      with_modified_env CHATWOOT_HUB_URL: 'https://custom.example.com' do
        allow(Rails).to receive(:env).and_return(ActiveSupport::StringInquirer.new('development'))

        expect(described_class.base_url).to eq('https://custom.example.com')
      end
    end
  end

  it 'does not sync to a development Hub override while Hub services are disabled' do
    with_modified_env DISABLE_TELEMETRY: 'true', CHATWOOT_HUB_URL: 'https://custom.example.com' do
      allow(Rails).to receive(:env).and_return(ActiveSupport::StringInquirer.new('development'))
      allow(RestClient).to receive(:post)

      expect(described_class.base_url).to eq('https://custom.example.com')
      expect(described_class.sync_with_hub(refresh_billing: true)).to be_nil
      expect(RestClient).not_to have_received(:post)
    end
  end

  it 'does not sync to the production Hub by default' do
    with_modified_env DISABLE_TELEMETRY: nil do
      allow(Rails).to receive(:env).and_return(ActiveSupport::StringInquirer.new('production'))
      allow(RestClient).to receive(:post)

      expect(described_class.sync_with_hub).to be_nil
      expect(RestClient).not_to have_received(:post)
    end
  end
end
