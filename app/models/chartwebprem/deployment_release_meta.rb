# frozen_string_literal: true

module Chartwebprem
  class DeploymentReleaseMeta < ApplicationRecord
    self.table_name = 'chartwebprem_deployment_release_meta'

    validates :tenant_id, :release_version, :bundle_sha256, presence: true
    validates :boot_time_sec, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  end
end
