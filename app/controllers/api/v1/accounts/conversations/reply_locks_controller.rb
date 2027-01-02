class Api::V1::Accounts::Conversations::ReplyLocksController < Api::V1::Accounts::Conversations::BaseController
  def create
    return head :not_found unless reply_lock_enabled?

    head :no_content if claim_reply_lock
  end
end
