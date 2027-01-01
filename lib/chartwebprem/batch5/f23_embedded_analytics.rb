require 'jwt'

class Chartwebprem::Batch5::F23EmbeddedAnalytics
  include Chartwebprem::RuntimePrimitives
  FEATURE_ID = 'R21-F23'.freeze
  ENTITY_KEY = 'chartwebprem_report_schedules_f23'.freeze
  EVENT_TYPE = 'com.meridian.r21.r37_embedded_analytics_executive_dashboards.v1'.freeze
  CONTRACT = 'contracts.bi.embed.jwt.v1'.freeze
  PERIODS = { 'daily' => 1, 'weekly' => 7, 'monthly' => 30 }.freeze

  def initialize(repo:, account:, user:)
    @repo = repo
    @account = account
    @user = user
    @scope = { tenant_id: account.id, feature_id: FEATURE_ID }
    @snapshot = Chartwebprem::ReportSnapshot.new(account: account, user: user)
  end

  def index
    { items: @repo.list_states(**@scope, limit: 50).select { |row| row[:created_by] == @user.id.to_s },
      snapshot: @snapshot.capture(7), contract: CONTRACT }
  end

  def schedule(cadence, key)
    raise ValidationError unless PERIODS.key?(cadence)

    fingerprint = Digest::SHA256.hexdigest([cadence, @user.id].to_json)
    @account.with_lock do
      prior = @repo.replay_for(key, fingerprint)
      next prior if prior

      report = @snapshot.capture(PERIODS.fetch(cadence))
      payload = { 'cadence' => cadence, 'request_digest' => fingerprint, 'report' => report[:report], 'digest' => report[:digest],
                  'membership_id' => membership.id, 'due_at' => self.class.next_run(cadence).iso8601 }
      @repo.create_state(**@scope, actor_id: @user.id, entity_key: ENTITY_KEY, payload: payload, idempotency_key: key)
    end
  end

  def remove(id, version)
    owned(id)
    @repo.delete_state(**@scope, id: id, expected_version: version)
  end

  def embed(proof)
    data = @snapshot.verify(proof)
    raise CircuitOpenError if TenantDegradedRegistry.new.degraded?(@account.id)

    url = provider_url
    expires = 60.seconds.from_now.to_i
    { url: url.to_s, expires_at: expires, token: sign(data, expires), digest: data[:digest] }
  rescue URI::InvalidURIError, KeyError, OpenSSL::PKey::PKeyError, JWT::EncodeError
    raise CircuitOpenError
  end

  def self.next_run(cadence)
    now = Time.current.utc.beginning_of_day
    cadence == 'monthly' ? now.next_month.beginning_of_month : now + PERIODS.fetch(cadence).days
  end

  private

  def provider_url
    url = URI.parse(ENV.fetch('CHARTWEBPREM_R37_URL'))
    raise CircuitOpenError unless url.is_a?(URI::HTTPS) && url.host.present? && !url.userinfo && !url.query && !url.fragment

    url
  end

  def owned(id)
    row = @repo.find_state(**@scope, id: id)
    raise NotFoundError unless row[:created_by] == @user.id.to_s

    row
  end

  def membership
    @account.account_users.administrator.find_by!(user_id: @user.id)
  end

  def sign(data, expires)
    private_key = OpenSSL::PKey::RSA.new(ENV.fetch('CHARTWEBPREM_R37_PRIVATE_KEY'))
    raise CircuitOpenError unless private_key.private? && private_key.n.num_bits >= 2048

    payload = { iss: 'r21', aud: 'r37', sub: @user.id.to_s, tenant_id: @account.id, membership_id: membership.id,
                report: 'conversation_status', snapshot: data[:report], digest: data[:digest], contract: CONTRACT,
                scope: 'dashboard:read', jti: SecureRandom.uuid, iat: Time.current.to_i, exp: expires }
    JWT.encode(payload, private_key, 'RS256', { kid: ENV.fetch('CHARTWEBPREM_R37_KEY_ID') })
  end
end
