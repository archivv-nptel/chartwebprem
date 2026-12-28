# A durable receipt without a prompt or generated text. Replaying an ambiguous
# request requires the original caller to supply the original input again.
class Chartwebprem::RoutingRequest
  include Chartwebprem::RuntimePrimitives
  ROUTER = Chartwebprem::Batch2::F10AiRouterDlp
  PROVIDER = Chartwebprem::RoutingProvider
  class Exhausted < StandardError; end

  def initialize(repository, principal)
    @repo = repository
    @tenant = principal.fetch(:tenant_id)
    @actor = principal.fetch(:actor_id)
    @service = ROUTER.new(repo: repository)
    @catalog = Chartwebprem::RouterCatalog.new(@tenant)
    @breaker = TenantCircuitBreaker.new
  end

  def call(id:, version:, key:, prompt:)
    @id = id
    @version = version
    @prompt = prompt
    @mode = current_policy[:payload].fetch('dlp_mode')
    @clean = @service.protect(prompt, @mode)
    @target = Digest::SHA256.hexdigest(PROVIDER.new(@tenant, nil).endpoint.to_s)
    trace = reserve(key)
    @row = events.find(trace.fetch(:id))
    result = { trace_id: @row.id, model: @row.payload.fetch('model'), replayed: trace.fetch(:replayed) }
    validate_receipt!
    return result.merge(status: 'delivered') if @row.status == 'delivered'

    result.merge(status: 'delivered', content: deliver)
  end

  private

  def events
    Chartwebprem::OutboxEvent.where(feature_id: ROUTER::FEATURE_ID, event_type: ROUTER::EVENT_TYPE, tenant_id: @tenant)
  end

  def current_policy
    policy = @catalog.current!(@service.get_route_policy(tenant_id: @tenant, id: @id))
    raise ConflictError unless policy[:version] == @version

    policy
  end

  def reserve(key)
    digest = Chartwebprem::RuntimePrimitives.hmac_sha256(Chartwebprem::CompositionRoot.signing_secret!, [@tenant, @id, @version, @target, @prompt])
    Account.find(@tenant).with_lock do
      prior = @repo.replay_for(key, digest)
      next prior if prior

      current_policy
      trace = new_trace(key, digest)
      data = { 'model' => trace[:payload].dig('selected_model', 'id'), 'destination' => @target }
      events.create!(id: trace[:id], payload: data, payload_sha256: signature(data, trace[:id]))
      trace
    end
  end

  def new_trace(key, digest)
    trace = @service.decision(tenant_id: @tenant, policy_id: @id, prompt: @prompt)
    trace.delete('sanitized_prompt')
    trace['dlp_findings'] = trace.fetch('dlp_findings').pluck('type').tally
    trace['request_digest'] = digest
    trace['policy_version'] = @version
    @repo.create_state(tenant_id: @tenant, actor_id: @actor, feature_id: ROUTER::FEATURE_ID,
                       entity_key: ROUTER::ENTITY_KEY, payload: trace, idempotency_key: key)
  end

  def signature(data, id)
    Chartwebprem::RuntimePrimitives.hmac_sha256(Chartwebprem::CompositionRoot.signing_secret!, [id, @tenant, data.sort])
  end

  def validate_receipt!
    raise ConflictError unless @row.payload_sha256 == signature(@row.payload, @row.id) && @row.payload['destination'] == @target
  end

  def claim!
    @row.with_lock do
      validate_receipt!
      raise Exhausted if @row.attempts >= 4 || @row.status == 'rejected'
      raise ConflictError unless available?

      @row.update!(status: 'sending', attempts: @row.attempts + 1)
    end
  end

  def available?
    @row.status == 'pending' || (@row.status == 'sending' && @row.updated_at < 15.seconds.ago) ||
      (@row.status == 'retry' && @row.updated_at <= Time.current)
  end

  def deliver
    raise PROVIDER::Unavailable if @breaker.open?(bucket)

    current_policy
    claim!
    publish
  end

  def bucket
    "r38:#{@tenant}:#{@target}"
  end

  def publish
    result = PROVIDER.new(@tenant, @row.id).call(model: @row.payload.fetch('model'), text: @clean)
    safe = @service.protect(result, @mode)
    finish('delivered')
    @breaker.record_success(bucket)
    current_policy
    safe
  rescue PROVIDER::Unavailable
    finish('retry', next_attempt)
    @breaker.record_failure(bucket)
    raise Exhausted if @row.attempts >= 4

    raise
  rescue PROVIDER::Rejected, ValidationError
    finish('rejected')
    raise PROVIDER::Rejected
  end

  def next_attempt
    Time.current + ((2**(@row.attempts - 1)) + rand).seconds
  end

  def finish(status, due = Time.current)
    attempt = @row.attempts
    @row.with_lock do
      raise ConflictError unless @row.status == 'sending' && @row.attempts == attempt

      @row.update!(status: status, updated_at: due)
    end
  end
end
