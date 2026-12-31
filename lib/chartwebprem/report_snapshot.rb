# Only the aggregate crosses the provider boundary. No caller-supplied HTML,
# filters, recipients, or customer identifiers are accepted.
class Chartwebprem::ReportSnapshot
  include Chartwebprem::RuntimePrimitives
  PERIODS = [1, 7, 30].freeze

  def initialize(account:, user:)
    @account = account
    @user = user
  end

  def capture(days)
    authorize!
    raise ValidationError unless days.is_a?(Integer) && PERIODS.include?(days)

    finish = Time.current.utc.beginning_of_day
    start = finish - days.days
    counts = status_counts(start, finish)
    report = { 'tenant_id' => @account.id, 'subject' => @user.id, 'from' => start.iso8601,
               'until' => finish.iso8601, 'counts' => counts }
    { report: report, proof: verifier.generate(report, expires_in: 10.minutes, purpose: purpose), digest: digest(report) }
  end

  def verify(token)
    authorize!
    raise ValidationError unless token.is_a?(String) && token.bytesize.between?(1, 4096)

    data = verifier.verified(token, purpose: purpose)
    raise NotFoundError unless data && data['tenant_id'] == @account.id && data['subject'] == @user.id

    { report: data, digest: digest(data) }
  end

  private

  def status_counts(start, finish)
    counts = @account.conversations.where(created_at: start...finish).group(:status).count
    Conversation.statuses.keys.index_with { |status| counts.fetch(status, 0) }
  end

  def authorize!
    raise NotFoundError unless @account.active? && @account.account_users.administrator.exists?(user_id: @user.id)
  end

  def digest(report)
    Digest::SHA256.hexdigest([report['tenant_id'], report['subject'], report['from'], report['until'], report['counts'].sort].to_json)
  end

  def purpose
    "r21-report-v1:#{@account.id}:#{@user.id}"
  end

  def verifier
    key = Chartwebprem::RuntimePrimitives.hmac_sha256(Chartwebprem::CompositionRoot.signing_secret!, 'r21-report-v1')
    ActiveSupport::MessageVerifier.new(key, digest: 'SHA256', serializer: JSON)
  end
end
