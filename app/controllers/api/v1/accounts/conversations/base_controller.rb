class Api::V1::Accounts::Conversations::BaseController < Api::V1::Accounts::BaseController
  include ScopedConversationAccess
  before_action :conversation
end
