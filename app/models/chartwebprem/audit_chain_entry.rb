# frozen_string_literal: true

module Chartwebprem
  class AuditChainEntry < ApplicationRecord
    self.table_name = 'chartwebprem_audit_chains'

    validates :tenant_id, :feature_id, :actor_id, :action, :prev_hash, :entry_hash, :signature, presence: true
  end
end
