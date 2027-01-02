class Chartwebprem::DraftRevision < ApplicationRecord
  self.table_name = 'chartwebprem_draft_revisions'

  def readonly?
    persisted?
  end
end
