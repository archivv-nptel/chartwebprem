class Chartwebprem::ReplySendReceipt < ApplicationRecord
  self.table_name = 'chartwebprem_reply_send_receipts'

  belongs_to :account
  belongs_to :conversation
  belongs_to :user
  belongs_to :message
  validates :request_key, format: { with: /\A[!-~]{1,128}\z/ }
  validates :payload_sha256, format: { with: /\A[0-9a-f]{64}\z/ }
  validate :scoped_message

  private

  def scoped_message
    return unless conversation && message
    return if conversation.account_id == account_id && message.account_id == account_id &&
              message.conversation_id == conversation_id && message.sender == user

    errors.add(:message, :invalid)
  end
end
