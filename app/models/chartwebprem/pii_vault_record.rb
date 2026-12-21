# frozen_string_literal: true

class Chartwebprem::PiiVaultRecord < ApplicationRecord
  self.table_name = 'chartwebprem_pii_vault_records'

  validates :tenant_id, :conversation_ref, presence: true
end
