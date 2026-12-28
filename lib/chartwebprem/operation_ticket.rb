# Short-lived transport credentials minted only after the HTTP admin gate.
class Chartwebprem::OperationTicket
  def self.issue(feature, membership)
    verifier.generate([membership.account_id, membership.user_id], purpose: feature, expires_in: 5.minutes)
  end

  def self.member(feature, ticket)
    return unless ticket.is_a?(String) && ticket.bytesize.between?(1, 2048)

    scope = verifier.verified(ticket, purpose: feature)
    return unless scope

    authorized(scope)
  end

  def self.authorized(scope)
    membership = AccountUser.includes(:account, :user).find_by(account_id: scope.first, user_id: scope.last)
    return unless membership&.administrator? && membership.account.active?

    guard = Chartwebprem::CompositionRoot.build_auth_guard(account: membership.account)
    membership if guard.authorize_member(headers: {}, membership: membership, required_permission: 'admin').ok
  end

  def self.verifier
    Rails.application.message_verifier('chartwebprem-transport-v1')
  end
  private_class_method :verifier, :authorized
end
