require 'rails_helper'
require Rails.root.join('db/migrate/20261228052237_align_captain_feature_flags')

RSpec.describe AlignCaptainFeatureFlags do
  let(:migration) { described_class.new }
  let(:account) { create(:account) }
  let(:base) { (1 << 4) | (1 << 17) | (1 << 27) }

  it 'preserves both low and high unrelated bits during the legacy Captain round trip' do
    mask = base | (1 << 18) | (1 << 25)
    account.update!(feature_flags_ext_1: mask)
    with_modified_env('CHARTWEBPREM_PREVIOUS_FLAG_LAYOUT' => 'captain_v1') do
      migration.up
      expect(account.reload.feature_flags_ext_1).to eq(base | (1 << 19) | (1 << 26))
      expect(account.feature_enabled?(:conversation_reply_lock)).to be(false)
      migration.down
      expect(account.reload.feature_flags_ext_1).to eq(mask)
    end
  end

  it 'never reinterprets a reply lease when its origin is ambiguous' do
    mask = base | (1 << 18)
    account.update!(feature_flags_ext_1: mask)
    with_modified_env('CHARTWEBPREM_PREVIOUS_FLAG_LAYOUT' => '') do
      expect { migration.up }.to raise_error(ActiveRecord::MigrationError)
    end
    with_modified_env('CHARTWEBPREM_PREVIOUS_FLAG_LAYOUT' => 'reply_lock') do
      migration.up
      migration.down
    end
    expect(account.reload.feature_flags_ext_1).to eq(mask)
  end

  it 'does not overwrite a live lease on rollback or an occupied destination on upgrade' do
    account.update!(feature_flags_ext_1: base | (1 << 18) | (1 << 26))
    with_modified_env('CHARTWEBPREM_PREVIOUS_FLAG_LAYOUT' => 'captain_v1') do
      expect { migration.up }.to raise_error(ActiveRecord::MigrationError)
      expect { migration.down }.to raise_error(ActiveRecord::MigrationError)
    end
  end
end
