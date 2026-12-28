require 'rails_helper'

RSpec.describe Notification::PushTestService do
  let(:user) { create(:user) }
  let(:subscription) { create(:notification_subscription, :fcm, user: user) }

  it 'reports skipped mobile delivery when Hub services are disabled and direct Firebase is unconfigured' do
    with_modified_env DISABLE_TELEMETRY: 'true', ENABLE_PUSH_RELAY_SERVER: 'true' do
      allow(GlobalConfigService).to receive(:load).with('FIREBASE_PROJECT_ID', nil).and_return(nil)
      allow(ChatwootHub).to receive(:send_push_with_response)

      results = described_class.new(user: user, subscription_ids: [subscription.id]).perform

      expect(results.first).to include(status: :skipped, message: 'No Firebase credentials and push relay disabled')
      expect(ChatwootHub).not_to have_received(:send_push_with_response)
    end
  end
end
