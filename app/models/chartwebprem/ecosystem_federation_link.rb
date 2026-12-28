# frozen_string_literal: true

class Chartwebprem::EcosystemFederationLink < ApplicationRecord
  self.table_name = 'chartwebprem_ecosystem_federation_links'

  validates :tenant_id, :peer_org_id, :attestation_hmac, :status, presence: true
end
