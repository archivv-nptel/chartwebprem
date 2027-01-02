class Api::V2::Chartwebprem::ReopenGuardController < Api::V2::Chartwebprem::TicketOperationsController
  OPERATION = ::Chartwebprem::Batch10::F46ReopenGuard
end
