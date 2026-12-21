# frozen_string_literal: true

class Chartwebprem::SocialEscalation < ApplicationRecord
  self.table_name = 'chartwebprem_social_escalations'

  validates :tenant_id, :platform, :social_handle, :intent_class, presence: true
end
