require 'rails_helper'

describe ChatwootHub do
  around do |example|
    with_modified_env DISABLE_TELEMETRY: 'false' do
      example.run
    end
  end

  describe 'disabled Hub services' do
    [nil, '', 'true', '1'].each do |setting|
      it "does not collect instance data or contact the Hub with DISABLE_TELEMETRY=#{setting.inspect}" do
        with_modified_env DISABLE_TELEMETRY: setting do
          allow(RestClient).to receive(:post)
          allow(described_class).to receive(:instance_config)
          allow(described_class).to receive(:instance_metrics)

          results = [
            described_class.sync_with_hub(refresh_billing: true),
            described_class.register_instance('Acme', 'Owner', 'owner@example.com'),
            described_class.emit_event('sample_event', {}),
            described_class.send_push({}),
            described_class.send_push_with_response({})
          ]

          expect(results).to eq([nil, nil, nil, nil, nil])

          expect(RestClient).not_to have_received(:post)
          expect(described_class).not_to have_received(:instance_config)
          expect(described_class).not_to have_received(:instance_metrics)
        end
      end
    end
  end

  describe '.base_url' do
    it 'uses the static hub url' do
      expect(described_class::DEFAULT_BASE_URL).to eq('https://hub.2.chatwoot.com')
      expect(described_class.base_url).to eq('https://hub.2.chatwoot.com')
    end
  end

  it 'generates installation identifier' do
    installation_identifier = described_class.installation_identifier
    expect(installation_identifier).not_to be_nil
    expect(described_class.installation_identifier).to eq installation_identifier
  end

  context 'when fetching sync_with_hub' do
    it 'get latest version from chatwoot hub' do
      version = '1.1.1'
      allow(RestClient).to receive(:post).and_return({ version: version }.to_json)
      expect(described_class.sync_with_hub['version']).to eq version
      expect(RestClient).to have_received(:post).with(described_class.ping_url, described_class.instance_config
        .merge(described_class.instance_metrics).to_json, { content_type: :json, accept: :json })
    end

    it 'asks hub to refresh billing when requested' do
      allow(RestClient).to receive(:post).and_return({ version: '1.1.1' }.to_json)
      described_class.sync_with_hub(refresh_billing: true)
      expect(RestClient).to have_received(:post).with(described_class.ping_url, described_class.instance_config
        .merge(refresh_billing: true).merge(described_class.instance_metrics).to_json, { content_type: :json, accept: :json })
    end

    it 'returns nil when chatwoot hub is down' do
      allow(RestClient).to receive(:post).and_raise(ExceptionList::REST_CLIENT_EXCEPTIONS.sample)
      expect(described_class.sync_with_hub).to be_nil
    end
  end

  context 'when register instance' do
    let(:company_name) { 'test' }
    let(:owner_name) { 'test' }
    let(:owner_email) { 'test@test.com' }

    it 'sends info of registration' do
      info = { company_name: company_name, owner_name: owner_name, owner_email: owner_email, subscribed_to_mailers: true }
      allow(RestClient).to receive(:post)
      described_class.register_instance(company_name, owner_name, owner_email)
      expect(RestClient).to have_received(:post).with(described_class.registration_url,
                                                      info.merge(described_class.instance_config).to_json, { content_type: :json, accept: :json })
    end
  end

  context 'when sending events' do
    let(:event_name) { 'sample_event' }
    let(:event_data) { { 'sample_data' => 'sample_data' } }

    it 'will send instance events' do
      info = { event_name: event_name, event_data: event_data }
      allow(RestClient).to receive(:post)
      described_class.emit_event(event_name, event_data)
      expect(RestClient).to have_received(:post).with(described_class.events_url,
                                                      info.merge(described_class.instance_config).to_json, { content_type: :json, accept: :json })
    end

    it 'will not send instance events when telemetry is disabled' do
      with_modified_env DISABLE_TELEMETRY: 'true' do
        info = { event_name: event_name, event_data: event_data }
        allow(RestClient).to receive(:post)
        described_class.emit_event(event_name, event_data)
        expect(RestClient).not_to have_received(:post)
          .with(described_class.events_url,
                info.merge(described_class.instance_config).to_json, { content_type: :json, accept: :json })
      end
    end
  end

  describe '.send_push_with_response' do
    it 'preserves push relay requests when the Hub is explicitly enabled' do
      info = { fcm_options: { token: 'device-token' } }
      allow(RestClient).to receive(:post).and_return('accepted')

      expect(described_class.send_push_with_response(info[:fcm_options])).to eq('accepted')
      expect(RestClient).to have_received(:post).with(described_class.push_notification_url,
                                                      info.merge(described_class.instance_config).to_json, { content_type: :json, accept: :json })
    end
  end
end
