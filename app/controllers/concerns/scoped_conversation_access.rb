module ScopedConversationAccess
  private

  def conversation
    route = request.path_parameters
    display = route[:conversation_id] || route.fetch(:id)
    @conversation ||= Current.account.conversations.find_by!(display_id: display)
    authorize @conversation, :show?
    authorize_relationship!(@conversation)
  end
end
