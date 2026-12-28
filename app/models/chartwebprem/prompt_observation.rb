class Chartwebprem::PromptObservation < ApplicationRecord
  self.table_name = 'chartwebprem_prompt_observations'

  belongs_to :assignment, class_name: 'Chartwebprem::PromptExperiment'
  belongs_to :receipt, class_name: 'Chartwebprem::OperationReceipt'
  validate :scope_matches

  private

  def scope_matches
    return unless receipt && assignment
    return if receipt.feature_id == 'R21-F66' && tenant_id == receipt.account_id && tenant_id == assignment.tenant_id &&
              receipt.result['assignment_id'] == assignment_id

    errors.add(:assignment, :invalid)
  end
end
