# frozen_string_literal: true

module Chartwebprem
  class CitationGuardedReply < ApplicationRecord
    self.table_name = 'chartwebprem_citation_guarded_replies'

    validates :tenant_id, :guard_status, :audit_sha256, presence: true
  end
end
