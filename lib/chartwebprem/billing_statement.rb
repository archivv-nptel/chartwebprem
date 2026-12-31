class Chartwebprem::BillingStatement
  include Chartwebprem::RuntimePrimitives

  def initialize(scope, inbox)
    @scope = scope
    @inbox = inbox
  end

  def invoices
    invoices = Chartwebprem::BillingReceipt.from(latest('invoice'), :chartwebprem_billing_receipts)
                                           .order(occurred_at: :desc, id: :desc).limit(20).to_a
    return [] if invoices.empty?

    ids = invoices.map(&:resource)
    credits = latest('credit').where("details->>'invoice' IN (?)", ids).map { |row| @inbox.verified(row).details }
    invoices.map { |row| reconcile(row, credits) }
  end

  private

  def reconcile(row, credits)
    amounts = @inbox.verified(row).details
    notes = credits.select { |entry| entry['invoice'] == row.resource && entry['status'] == 'issued' }
    raise ConflictError if notes.any? { |entry| entry['currency'] != amounts['currency'] }

    reduction = notes.pluck('amount').sum
    raise ConflictError if reduction > amounts['total']

    adjusted = amounts['status'] == 'void' ? 0 : amounts['total'] - reduction
    amounts.merge('invoice' => row.resource, 'credits' => reduction, 'adjusted_total' => adjusted)
  end

  def latest(kind)
    @scope.where(kind: kind).select('DISTINCT ON (resource) chartwebprem_billing_receipts.*')
          .order(:resource, occurred_at: :desc)
          .order(Arel.sql("CASE details->>'status' WHEN 'void' THEN 0 WHEN 'paid' THEN 1 ELSE 2 END, provider_event DESC"))
  end
end
