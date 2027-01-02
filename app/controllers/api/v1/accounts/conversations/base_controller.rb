class Api::V1::Accounts::Conversations::BaseController < Api::V1::Accounts::BaseController
  before_action :conversation

  private

  def conversation
    @conversation ||= Current.account.conversations.find_by!(display_id: params[:conversation_id])
    authorize @conversation, :show?
  end

  def reply_lock_enabled?
    Current.user.is_a?(User) && Current.account.feature_enabled?('conversation_reply_lock')
  end

  def claim_reply_lock(draft: nil)
    return true if Conversations::ReplyLock.new(@conversation, Current.user).claim(draft: draft)

    render json: { error: I18n.t('conversations.reply_lock.conflict'), code: 'reply_locked' }, status: :conflict
    false
  rescue Redis::BaseError, RedisClient::Error, ConnectionPool::TimeoutError => e
    Rails.logger.warn("Reply lock unavailable for conversation #{@conversation.id} (#{e.class})")
    render json: { error: I18n.t('conversations.reply_lock.unavailable'), code: 'reply_lock_unavailable' }, status: :service_unavailable
    false
  end
end
