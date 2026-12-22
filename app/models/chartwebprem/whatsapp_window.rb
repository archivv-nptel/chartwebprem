# frozen_string_literal: true

module Chartwebprem
  class WhatsappWindow < ApplicationRecord
    self.table_name = 'chartwebprem_whatsapp_windows'

    validates :tenant_id, :phone_e164, :window_status, presence: true
  end
end
