class KnowledgeChangesChannel < ApplicationCable::Channel
  FEATURE = 'R21-F03'.freeze

  def self.stream_name(account_id)
    "chartwebprem:articles:#{account_id}"
  end

  def subscribed
    membership = current_member
    return reject unless membership

    @account_id = membership.account_id
    stream_from self.class.stream_name(@account_id), coder: ActiveSupport::JSON do |change|
      if current_member&.account_id == @account_id
        connection.transmit_article_change(change)
      else
        stop_all_streams
      end
    end
  end

  private

  def current_member
    Chartwebprem::OperationTicket.member(FEATURE, params[:ticket])
  end
end
