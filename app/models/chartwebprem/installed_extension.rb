# frozen_string_literal: true

class Chartwebprem::InstalledExtension < ApplicationRecord
  self.table_name = 'chartwebprem_installed_extensions'

  validates :tenant_id, :plugin_slug, :manifest_sha256, :status, presence: true
end
