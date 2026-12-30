class Api::V2::Chartwebprem::BusinessHoursSlaClockController < Api::V2::Chartwebprem::TicketOperationsController
  OPERATION = ::Chartwebprem::Batch11::F52BusinessHoursSlaClock

  def show
    ticket = Current.account.conversations.find_by!(display_id: params[:conversation_id])
    authorize ticket, :show?
    clock = ::Chartwebprem::SlaClock.find_by!(account_id: Current.account.id, conversation_id: ticket.id, configuration_id: params[:id])
    render json: clock.snapshot
  end
end
