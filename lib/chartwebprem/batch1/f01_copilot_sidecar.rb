class Chartwebprem::Batch1::F01CopilotSidecar
  def initialize(membership, conversation)
    @membership = membership
    @conversation = conversation
  end

  def submit(key:, payload:)
    account = @membership.account
    raise Pundit::NotAuthorizedError unless account.active? && account.id == @conversation.account_id
    raise Pundit::NotAuthorizedError unless payload.fetch('conversation_id') == @conversation.display_id

    service = Core::Ts::CopilotSidecarService.new(account_user: @membership, conversation: @conversation)
    service.submit(key: key, payload: payload)
  end
end
