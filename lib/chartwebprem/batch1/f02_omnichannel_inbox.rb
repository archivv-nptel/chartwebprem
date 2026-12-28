# frozen_string_literal: true

# R21-F02: Omnichannel Unified Inbox (Web / WhatsApp / Email).
# Zero-copy chunked streaming ingestion with SHA-256 integrity verification,
# adaptive worker backpressure, optimistic locking, immutable usage ledger,
# per-tenant circuit breaking/rate limiting/degraded mode, CloudEvents 1.0, and SSE.
class Chartwebprem::Batch1::F02OmnichannelInbox
  include Chartwebprem::Batch1::MessageChecksum

  RuntimePrimitives = Chartwebprem::RuntimePrimitives
  FEATURE_ID = 'R21-F02'
  ENTITY_KEY = 'chartwebprem_core_f02_state_f02'
  EVENT_TYPE = 'com.meridian.r21.omnichannel_unified_inbox_web_wa_email.v1'
  EVENT_SOURCE = '/api/v2/chartwebprem/omnichannel_inbox'
  SLA_P95_MS = 650.0

  ALLOWED_CHANNELS = %w[web whatsapp email].freeze
  DEFAULT_MAX_INFLIGHT = 64
  DEFAULT_BATCH_SIZE = 16
  DEFAULT_CHUNK_BYTES = 16_384
  MAX_PAYLOAD_BYTES = 1_048_576

  attr_reader :max_inflight, :batch_size, :chunk_bytes

  def initialize(repo:, circuit_breaker: nil, rate_limiter: nil, degraded_registry: nil, **options)
    @repo = repo
    @circuit_breaker = circuit_breaker || RuntimePrimitives::TenantCircuitBreaker.new
    @rate_limiter = rate_limiter || RuntimePrimitives::TenantRateLimiter.new
    @degraded_registry = degraded_registry || RuntimePrimitives::TenantDegradedRegistry.new
    @max_inflight = options.fetch(:max_inflight, DEFAULT_MAX_INFLIGHT)
    @batch_size = options.fetch(:batch_size, DEFAULT_BATCH_SIZE)
    @chunk_bytes = options.fetch(:chunk_bytes, DEFAULT_CHUNK_BYTES)
    validate_setup!
  end

  def create_message(tenant_id:, actor_id:, channel:, body:, **options)
    enforce_runtime_guards!(tenant_id)
    norm = validate_channel!(channel)
    with_backpressure do
      ingestion = ingest_chunked(body: body, expected_sha256: options[:expected_sha256])
      payload = build_payload(norm, body, options, ingestion, tenant_id)
      record = persist_message(tenant_id, actor_id, payload, options[:idempotency_key])
      finalize_create(tenant_id, record, record.fetch(:replayed), ingestion)
    end
  rescue ActiveRecord::ConnectionTimeoutError, ActiveRecord::ConnectionNotEstablished
    @circuit_breaker.record_failure(tenant_id)
    raise
  end

  def get_message(tenant_id:, id:)
    enforce_runtime_guards!(tenant_id)
    row = @repo.find_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
    raise RuntimePrimitives::NotFoundError unless row[:payload]['record_type'] == 'message'

    row
  end

  def list_messages(tenant_id:, channel: nil, limit: 50)
    enforce_runtime_guards!(tenant_id)
    filter = { record_type: 'message' }
    filter[:channel] = validate_channel!(channel) if channel.present?
    @repo.list_states(tenant_id: tenant_id, feature_id: FEATURE_ID, limit: limit, filter: filter)
  end

  def update_message(tenant_id:, actor_id:, id:, expected_version:, **options)
    @repo.check_actor!(tenant_id, actor_id)
    current = get_message(tenant_id: tenant_id, id: id)
    merged = merge_update_payload(current[:payload], options[:body], options[:metadata], options[:expected_sha256])
    updated = @repo.update_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id,
                                 expected_version: expected_version, payload: merged, status: options[:status])
    event = build_event(tenant_id, updated[:id], 'updated', updated)
    { record: updated, event: event, sla_p95_ms: SLA_P95_MS }
  end

  def delete_message(tenant_id:, actor_id:, id:, **_options)
    @repo.check_actor!(tenant_id, actor_id)
    get_message(tenant_id: tenant_id, id: id)
    deleted = @repo.delete_state(tenant_id: tenant_id, feature_id: FEATURE_ID, id: id)
    usage_total = @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
    data = { id: id.to_s, deleted: deleted, usage_refunded: false, usage_total: usage_total }
    event = RuntimePrimitives.cloud_event(
      type: EVENT_TYPE, source: EVENT_SOURCE, subject: "message:#{id}:deleted",
      tenant_id: tenant_id, data: data
    )
    data.merge(event: event, sla_p95_ms: SLA_P95_MS)
  end

  def stream_events(tenant_id:, limit: 20)
    records = list_messages(tenant_id: tenant_id, limit: limit)
    frames = records.map do |rec|
      ev = build_event(tenant_id, rec[:id], 'snapshot', rec)
      RuntimePrimitives.format_sse(event: 'message.progress', data: ev, id: ev['id'])
    end
    done = { tenant_id: tenant_id.to_s, count: records.length, sla_p95_ms: SLA_P95_MS }
    frames << RuntimePrimitives.format_sse(event: 'stream.complete', data: done)
    frames.join
  end

  def total_usage(tenant_id:)
    @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID)
  end

  def set_degraded(tenant_id:, enabled:)
    @degraded_registry.set(tenant_id, enabled)
  end

  def degraded?(tenant_id:)
    @degraded_registry.degraded?(tenant_id)
  end

  def inflight_count
    Chartwebprem::Batch1::InboxCapacity.count
  end

  private

  def validate_setup!
    raise ArgumentError unless @repo && @max_inflight.positive? && @batch_size.positive? && @chunk_bytes >= 64
  end

  def enforce_runtime_guards!(tenant_id)
    raise RuntimePrimitives::CircuitOpenError, "Circuit open for tenant #{tenant_id}" if @circuit_breaker.open?(tenant_id)
    return if @rate_limiter.allow?(tenant_id)

    raise RuntimePrimitives::RateLimitError, "Rate limit exceeded for tenant #{tenant_id}"
  end

  def with_backpressure(&)
    Chartwebprem::Batch1::InboxCapacity.with_slot(@max_inflight, &)
  end

  def validate_channel!(channel)
    norm = channel.to_s.strip.downcase
    return norm if ALLOWED_CHANNELS.include?(norm)

    raise RuntimePrimitives::ValidationError, "Unsupported channel '#{channel}'. Allowed: #{ALLOWED_CHANNELS.join(', ')}"
  end

  def build_payload(channel, body, options, ingestion, tenant_id)
    {
      'record_type' => 'message',
      'channel' => channel,
      'body' => body.to_s,
      'sender' => options[:sender].to_s,
      'thread_id' => options[:thread_id].to_s,
      'metadata' => options.fetch(:metadata, {}),
      'checksum_sha256' => ingestion[:sha256],
      'byte_size' => ingestion[:bytes],
      'chunk_count' => ingestion[:chunks],
      'batch_size' => ingestion[:batch_size],
      'degraded_mode' => @degraded_registry.degraded?(tenant_id)
    }
  end

  def persist_message(tenant_id, actor_id, payload, idempotency_key)
    @repo.create_state(
      tenant_id: tenant_id, feature_id: FEATURE_ID, entity_key: ENTITY_KEY,
      payload: payload, actor_id: actor_id, idempotency_key: idempotency_key
    )
  end

  def finalize_create(tenant_id, record, replayed, ingestion)
    @circuit_breaker.record_success(tenant_id)
    event = build_event(tenant_id, record[:id], replayed ? 'replayed' : 'ingested', record)
    {
      record: record, event: event, replayed: replayed, ingestion: ingestion,
      usage_total: @repo.total_usage(tenant_id: tenant_id, feature_id: FEATURE_ID),
      sla_p95_ms: SLA_P95_MS
    }
  end

  def merge_update_payload(current_payload, body, metadata, expected_sha256)
    merged = current_payload.dup
    unless body.nil?
      ingestion = ingest_chunked(body: body, expected_sha256: expected_sha256)
      merged['body'] = body.to_s
      merged['checksum_sha256'] = ingestion[:sha256]
      merged['byte_size'] = ingestion[:bytes]
      merged['chunk_count'] = ingestion[:chunks]
    end
    merged['metadata'] = metadata if metadata.is_a?(Hash)
    merged
  end

  def build_event(tenant_id, id, action, record)
    RuntimePrimitives.cloud_event(
      type: EVENT_TYPE, source: EVENT_SOURCE, subject: "message:#{id}:#{action}",
      tenant_id: tenant_id, data: { id: id, action: action, version: record[:version], status: record[:status],
                                    channel: record[:payload]['channel'],
                                    checksum_sha256: record[:payload]['checksum_sha256'],
                                    degraded_mode: record[:payload]['degraded_mode'] }
    )
  end
end
