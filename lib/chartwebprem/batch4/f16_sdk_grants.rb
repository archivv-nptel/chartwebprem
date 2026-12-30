class Chartwebprem::Batch4::F16SdkGrants
  include Chartwebprem::RuntimePrimitives
  FEATURE_ID = 'R21-F16'.freeze
  ENTITY_KEY = 'chartwebprem_api_key_grants_f16'.freeze
  EVENT_TYPE = 'com.meridian.r21.frozen_v1_0_openapi_grpc_typed_client_sdks.v1'.freeze
  FROZEN_SPEC_VERSION = '1.0.0'.freeze
  ALLOWED_TARGETS = %w[typescript ruby python go].freeze
  ALLOWED_SCOPES = %w[read:conversations write:conversations read:analytics admin:sdk].freeze

  def initialize(repo:, tenant_id:, actor_id:)
    @repo = repo
    @actor = actor_id
    @scope = { tenant_id: tenant_id, feature_id: FEATURE_ID }
  end

  TARGET_FILES = { 'typescript' => %w[client.ts transport.ts], 'python' => %w[client.py transport.py],
                   'ruby' => %w[client.rb client.rbs], 'go' => %w[client.go transport.go] }.freeze
  MANIFESTS = TARGET_FILES.transform_values do |files|
    (files + %w[account.proto openapi.json]).index_with { |file| Digest::SHA256.file(Rails.root.join('sdk/v1', file)).hexdigest }
  end.freeze

  def create_grant(input, key)
    raise CircuitOpenError if Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new.degraded?(@scope[:tenant_id])

    data = normalize(input)
    fingerprint = Digest::SHA256.hexdigest(data.to_json)
    Account.find(@scope[:tenant_id]).with_lock do
      previous = @repo.replay_for(key, fingerprint)
      next envelope(previous) if previous

      issue(data, fingerprint, key)
    end
  end

  def rotate(id, version, key, ttl)
    raise CircuitOpenError if Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new.degraded?(@scope[:tenant_id])

    fingerprint = Digest::SHA256.hexdigest(['rotate', id, version, ttl].to_json)
    Account.find(@scope[:tenant_id]).with_lock do
      previous = @repo.replay_for(key, fingerprint)
      next envelope(previous) if previous

      data = get(id).fetch(:payload).slice('name', 'scopes', 'sdk_targets').merge('ttl_seconds' => ttl)
      @repo.delete_state(**@scope, id: id, expected_version: version)
      issue(normalize(data), fingerprint, key)
    end
  end

  def list
    @repo.list_states(**@scope, limit: 100).map { |row| public_record(row) }
  end

  def get(id)
    public_record(@repo.find_state(**@scope, id: id))
  end

  def restrict(id, version, scopes)
    row = @repo.find_state(**@scope, id: id)
    selected = selection(scopes, ALLOWED_SCOPES)
    raise ValidationError if (selected - row.dig(:payload, 'scopes')).any?

    payload = row[:payload].merge('scopes' => selected)
    envelope(@repo.update_state(**@scope, id: id, expected_version: version, payload: payload))
  end

  private

  def issue(data, fingerprint, key)
    raw = SecureRandom.hex(32)
    expires = Time.current.to_i + data.delete('ttl_seconds')
    payload = data.merge('sdk_manifests' => MANIFESTS.slice(*data.fetch('sdk_targets')), 'request_digest' => fingerprint,
                         'expires_at' => expires, 'frozen_spec_version' => FROZEN_SPEC_VERSION)
    row = @repo.create_state(**@scope, actor_id: @actor, entity_key: ENTITY_KEY, payload: payload, idempotency_key: key)
    Chartwebprem::SdkCredential.create!(tenant_id: @scope[:tenant_id], state_id: row.fetch(:id),
                                        token_sha256: Digest::SHA256.hexdigest(raw), expires_at: Time.zone.at(expires))
    envelope(row).merge(issued_token_once: "cwp_v1_#{row[:id]}.#{raw}")
  end

  def normalize(input)
    name = input['name']
    ttl = input.fetch('ttl_seconds', 86_400)
    raise ValidationError unless name.is_a?(String) && name.present? && name.bytesize <= 128 && name.exclude?("\0")
    raise ValidationError unless ttl.is_a?(Integer) && ttl.between?(60, 7_776_000)

    { 'name' => name.strip, 'scopes' => selection(input['scopes'], ALLOWED_SCOPES),
      'sdk_targets' => selection(input.fetch('sdk_targets', ALLOWED_TARGETS), ALLOWED_TARGETS), 'ttl_seconds' => ttl }
  end

  def selection(items, allowed)
    raise ValidationError unless items.is_a?(Array) && items.present? && items.uniq == items && (items - allowed).empty?

    items.sort
  end

  def public_record(row)
    row.slice(:id, :version, :created_by, :created_at).merge(payload: row.fetch(:payload).except('token_sha256', 'request_digest'))
  end

  def envelope(row)
    event = Chartwebprem::RuntimePrimitives.cloud_event(type: EVENT_TYPE, source: '/api/v2/chartwebprem/sdk-grants', subject: row[:id],
                                                        tenant_id: @scope[:tenant_id], data: { version: row[:version] })
    event['id'] = "#{row[:id]}-#{row[:version]}"
    event['time'] = row.fetch(:updated_at).utc.iso8601
    { record: public_record(row), event: event, replayed: row.fetch(:replayed, false) }
  end
end
