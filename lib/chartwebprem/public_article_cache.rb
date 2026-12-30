# Only the renderer output is shared. The controller resolves the portal and
# publication state first and builds a fresh response for every visitor.
class Chartwebprem::PublicArticleCache
  LOCAL = ActiveSupport::Cache::MemoryStore.new(size: 16.megabytes)
  LOCKS = Array.new(128) { Mutex.new }.freeze
  REQUEST_HEADERS = %w[Authorization Cookie Access-Token Api-Access-Token X-Api-Key X-Auth-Token Last-Event-ID].freeze
  MAX_BYTES = 256.kilobytes
  REDIS_ERRORS = [Redis::BaseError, RedisClient::Error, ConnectionPool::TimeoutError].freeze
  Result = Struct.new(:html, :source)
  VERSION = 'article-v1'.freeze

  def self.anonymous?(request)
    request.get? && request.format.html? && request.query_string.empty? &&
      REQUEST_HEADERS.none? { |header| request.headers[header].present? } &&
      request.headers['Accept'].to_s.exclude?('text/event-stream')
  end

  def self.invalidate(article)
    fields = %w[content locale updated_at status portal_id account_id]
    return unless article.destroyed? || article.saved_changes.keys.intersect?(fields)

    previous = article.destroyed? ? article : Article.new(article.attributes.merge(article.saved_changes.transform_values(&:first)))
    new(previous).purge if previous.published?
  end

  def self.verifier
    @verifier ||= ActiveSupport::MessageVerifier.new(Rails.application.key_generator.generate_key('cw-public-article-v1'),
                                                     digest: 'SHA256', serializer: JSON)
  end

  def initialize(article)
    @article = article
  end

  def version
    Digest::SHA256.hexdigest([VERSION, @article.account_id, @article.portal_id, 'public', @article.locale,
                              @article.id, @article.updated_at.utc.iso8601(6), @article.status, @article.content].to_json)
  end

  def key
    "cw:edge:#{version}"
  end

  def fetch
    return Result.new(render, 'bypass') unless cacheable?

    identity = key
    value = LOCAL.read(identity)
    return Result.new(value, 'memory') if value

    LOCKS[identity.hash % LOCKS.size].synchronize do
      value = LOCAL.read(identity)
      value ? Result.new(value, 'coalesced') : fill(identity)
    end
  rescue StandardError => error
    Rails.logger.warn("Public article cache bypassed: #{error.class}: #{error.message}")
    Result.new(render, 'miss')
  end

  def render
    ChatwootMarkdownRenderer.new(@article.content.to_s).render_article
  end

  def purge
    identity = key
    LOCAL.delete(identity)
    Redis::Alfred.delete(identity)
  rescue *REDIS_ERRORS
    # A different publication version is already unreachable by this key.
    nil
  end

  private

  def cacheable?
    ENV.fetch('CHARTWEBPREM_ARTICLE_CACHE', 'true') == 'true' && @article.persisted? && @article.published? &&
      !@article.changed? && @article.content.to_s.bytesize <= MAX_BYTES
  end

  def fill(identity)
    value = read_shared(identity)
    source = value ? 'redis' : 'miss'
    unless value
      value = render
      return Result.new(value, 'bypass') if value.bytesize > MAX_BYTES

      write_shared(identity, value)
    end
    LOCAL.write(identity, value, expires_in: value.bytesize > 64.kilobytes ? 15.seconds : 60.seconds)
    Result.new(value, source)
  end

  def read_shared(identity)
    token = Redis::Alfred.get(identity)
    return if token.blank? || token.bytesize > 1.megabyte

    html = self.class.verifier.verified(token, purpose: identity)
    # Only authenticated output from this publication's renderer may be trusted.
    ActiveSupport::SafeBuffer.new(html) if html.is_a?(String) && html.bytesize <= MAX_BYTES
  rescue *REDIS_ERRORS, ArgumentError, JSON::ParserError
    nil
  end

  def write_shared(identity, value)
    signed = self.class.verifier.generate(value.to_s, purpose: identity, expires_in: 5.minutes)
    Redis::Alfred.setex(identity, signed, 300)
  rescue *REDIS_ERRORS
    nil
  end
end
