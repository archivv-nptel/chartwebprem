# Push permission and capacity checks ahead of the two time-bounded sources.
# R22 grants are short-lived and never supplied by the requesting agent.
class Chartwebprem::VoiceCandidates
  include Chartwebprem::RuntimePrimitives
  MAX = 256
  FEATURE = 'operations.R21-F06'.freeze

  def initialize(ticket)
    @ticket = ticket
    @account = ticket.account
  end

  def authorized
    row = latest_roster
    return [] unless row && row.created_by == ENV['CHARTWEBPREM_R22_PUBLISHER_ID'] && row.payload.fetch('observed_at') > 5.minutes.ago.to_i
    return [] unless @account.account_users.administrator.exists?(user_id: row.created_by)

    ids = row.payload.fetch('eligible')
    @account.account_users.where(user_id: @ticket.inbox.members.where(id: ids).select(:id)).order(:user_id).limit(MAX).pluck(:user_id)
  end

  def ranked_inputs
    available = online_ids
    return [] if available.empty?

    latency, quality = metrics(available)
    load = active_load(available)
    available.map do |id|
      { agent_id: id, online: true, active_calls: load.fetch(id.to_s, 0),
        latency_ms: latency[id] ? (latency[id] * 1000).round : nil, quality_score: quality[id]&.to_f }
    end
  end

  private

  def online_ids
    members = @account.account_users.where(user_id: authorized).order(:user_id)
    members.filter_map do |member|
      id = member.user_id
      next if member.auto_offline? && !OnlineStatusTracker.get_presence(@account.id, 'User', id)

      id if (OnlineStatusTracker.get_status(@account.id, id) || member.availability) == 'online'
    end
  end

  def latest_roster
    Chartwebprem::StateRecord.where(tenant_id: @account.id, feature_id: FEATURE)
                             .where('payload @> ?::jsonb', { roster: @ticket.inbox_id }.to_json).order(created_at: :desc).first
  end

  def metrics(available)
    # Both source queries run inside the invitation transaction. PostgreSQL
    # can spill aggregates to temporary files without materializing all rows.
    @account.class.connection.execute("SET LOCAL work_mem = '4MB'")
    @account.class.connection.execute('SET LOCAL max_parallel_workers_per_gather = 0')
    latency = ReportingEvent.where(account_id: @account.id, inbox_id: @ticket.inbox_id, user_id: available, name: 'first_response')
                            .where(created_at: 30.days.ago..).group(:user_id).average(:value)
    quality = @account.csat_survey_responses.filter_by_inbox_id([@ticket.inbox_id]).where(assigned_agent_id: available)
                      .where(csat_survey_responses: { created_at: 30.days.ago.. }).group(:assigned_agent_id).average(:rating)
    [latency, quality]
  end

  def active_load(ids)
    Chartwebprem::StateRecord.where(tenant_id: @account.id, feature_id: FEATURE)
                             .where("payload->>'phase' IN ('awaiting_consent','authorized','ready') AND payload->>'host' IN (?)", ids.map(&:to_s))
                             .where("(payload->>'expires_at')::bigint > ?", Time.current.to_i).group("payload->>'host'").count
  end
end
