# frozen_string_literal: true

class Chartwebprem::CollisionLock < ApplicationRecord
  self.table_name = 'chartwebprem_collision_locks'

  validates :tenant_id, :ticket_id, :lock_holder_id, :draft_sha256, presence: true
end
