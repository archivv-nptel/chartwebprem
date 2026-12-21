# frozen_string_literal: true

class Chartwebprem::WhatsappWindow < ApplicationRecord
  self.table_name = 'chartwebprem_whatsapp_windows'

  validates :tenant_id, :phone_e164, :window_status, presence: true
end
