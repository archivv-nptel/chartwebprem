module Chartwebprem::ReindexesPortal
  extend ActiveSupport::Concern

  included do
    after_destroy :queue_public_index_update
    after_save :queue_public_index_update
  end

  private

  def queue_public_index_update
    Chartwebprem::PortalReindex.content_changed(self)
  end
end
