# frozen_string_literal: true

module Chartwebprem
  class SocialEscalation < ApplicationRecord
    self.table_name = 'chartwebprem_social_escalations'

    validates :tenant_id, :platform, :social_handle, :intent_class, presence: true
  end
end
