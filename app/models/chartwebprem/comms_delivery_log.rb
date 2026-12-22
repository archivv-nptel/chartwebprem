# frozen_string_literal: true

module Chartwebprem
  class CommsDeliveryLog < ApplicationRecord
    self.table_name = 'chartwebprem_comms_delivery_log'

    validates :tenant_id, :sender_domain, :recipient_hash, :mta_sts_mode, :status, presence: true
  end
end
