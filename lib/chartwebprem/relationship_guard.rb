# Local account membership and native authorization remain mandatory. Never
# cache grants. Every lease renewal and every mutation checks fresh relations.
class Chartwebprem::RelationshipGuard
  include Chartwebprem::RuntimePrimitives
  PROVIDER = Chartwebprem::AuthzedClient
  READS = %w[read list_conversations].freeze
  WRITES = %w[write create_conversation].freeze

  def self.revision_key(tenant)
    "authzed:#{tenant}:revision"
  end

  def self.enabled?(account)
    tenants = ENV.fetch('CHARTWEBPREM_AUTHZED_ACCOUNTS', '').strip
    return false if tenants.empty?

    ids = tenants.split(',', -1).map(&:strip)
    raise PROVIDER::Unavailable unless ids.all? { |v| v.match?(/\A[1-9]\d*\z/) }

    ids.include?(account.id.to_s)
  end

  def initialize(account, membership)
    @account = account
    @membership = membership
    @bucket = "authzed:#{account.id}"
    @breaker = TenantCircuitBreaker.new
  end

  def authorize!(resource, permission)
    return true unless self.class.enabled?(@account)

    validate!(resource, permission)
    enforce!(resource, permission)
  rescue Redis::BaseError, RedisClient::Error, ConnectionPool::TimeoutError
    raise PROVIDER::Unavailable
  end

  private

  def validate!(resource, permission)
    raise ForbiddenError unless @membership && @membership.account_id == @account.id && @account.active?
    raise ForbiddenError unless (READS + WRITES).include?(permission)
    raise ForbiddenError unless owned?(resource)
  end

  def owned?(resource)
    resource == @account || (resource.is_a?(Conversation) && resource.persisted? && resource.account_id == @account.id)
  end

  def enforce!(resource, permission)
    input = Chartwebprem::AuthzedProtocol.request(@account.id, @membership.user_id, resource, permission)
    key = denial_key(input) if READS.include?(permission)
    raise ForbiddenError if key && Redis::Alfred.get(key)

    # A cached denial cannot grant access. Recheck membership before every possible grant.
    raise ForbiddenError unless @account.account_users.exists?(id: @membership.id, user_id: @membership.user_id)

    check_capacity!

    result = query(input)
    return result.fetch(:token) if result.fetch(:allowed)

    Redis::Alfred.setex(key, Digest::SHA256.hexdigest(result.fetch(:token)), 60) if key
    raise ForbiddenError
  end

  def check_capacity!
    raise RateLimitError unless TenantRateLimiter.new.allow?(@bucket)
    raise PROVIDER::Unavailable if @breaker.open?(@bucket)
  end

  def denial_key(input)
    revision = Redis::Alfred.get(self.class.revision_key(@account.id))
    "#{@bucket}:denied:#{revision}:#{Digest::SHA256.hexdigest(input.to_proto)}"
  end

  def query(input)
    result = PROVIDER.new.check(input)
    @breaker.record_success(@bucket)
    result
  rescue PROVIDER::Unavailable
    @breaker.record_failure(@bucket)
    raise
  end
end
