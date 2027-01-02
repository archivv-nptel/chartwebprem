class Api::V2::Chartwebprem::CollisionLockController < Api::V2::Chartwebprem::BaseController
  before_action :load_lease

  def create
    return head :bad_request unless request.request_parameters.empty?

    render_claim @lease.claim
  end

  def destroy
    return head :bad_request unless request.request_parameters.empty?

    render_claim @lease.release
  end

  private

  def configuration_permission
    'write'
  end

  def load_lease
    return head :not_found unless Current.account.feature_enabled?('conversation_reply_lock')

    conversation = Current.account.conversations.find_by!(display_id: request.path_parameters.fetch(:conversation_id))
    authorize conversation, :show?
    @lease = Conversations::ReplyLock.new(conversation, Current.user)
  end

  def render_claim(success)
    return head :no_content if success

    render json: { error: 'reply_locked' }, status: :conflict
  end
end
