class Chartwebprem::Batch5::F25FeatureFlags
  include Chartwebprem::RuntimePrimitives
  FEATURE_ID = 'R21-F25'.freeze
  ENTITY_KEY = 'chartwebprem_experiment_assignments_f25'.freeze
  EVENT_TYPE = 'com.meridian.r21.r16_feature_flags_controlled_rollout_sdk.v1'.freeze
  CONTRACT = 'contracts.telemetry.otel.v1'.freeze
  FIELDS = %w[environment flag revision basis_points variant expires].freeze

  def initialize(account:, user:, repo:)
    @account = account
    @actor = user.id
    @repo = repo
    @scope = { tenant_id: account.id, feature_id: FEATURE_ID }
  end

  def list
    rows = @repo.list_states(**@scope, limit: 100)
    degraded = TenantDegradedRegistry.new.degraded?(@account.id)
    { items: rows.map { |row| present(row, degraded) }, contract: CONTRACT }
  end

  def read(id)
    present(@repo.find_state(**@scope, id: id))
  end

  def publish(data, key)
    @repo.check_actor!(@account.id, @actor)
    flag = data.slice(*FIELDS).to_h
    validate(flag)
    authenticate(flag, data.fetch('signature'))
    raise CircuitOpenError if TenantDegradedRegistry.new.degraded?(@account.id)

    digest = Chartwebprem::RuntimePrimitives.sha256_hex(flag)
    @account.with_lock do
      replay = @repo.replay_for(key, digest)
      next present(replay) if replay

      create_or_replace(flag.merge('request_digest' => digest), key)
    end
  end

  def disable(id, version)
    row = @repo.find_state(**@scope, id: id)
    return present(row) if row[:status] == 'disabled' && row[:version] == version + 1

    present(@repo.update_state(**@scope, id: id, expected_version: version, status: 'disabled', payload: row[:payload]))
  end

  private

  def create_or_replace(flag, key)
    filter = flag.slice('environment', 'flag')
    prior = @repo.list_states(**@scope, filter: filter, limit: 1).first
    if prior
      raise ConflictError unless flag['revision'] > prior[:payload]['revision']

      updated = @repo.update_state(**@scope, id: prior[:id], payload: flag, expected_version: prior[:version], status: prior[:status])
      Chartwebprem::IdempotencyRecord.create!(tenant_id: @account.id, feature_id: "operations.#{FEATURE_ID}", state_id: prior[:id],
                                              idempotency_key: key, request_digest: flag.fetch('request_digest'))
      return present(updated).merge(replayed: false)
    end
    raise ValidationError if @repo.list_states(**@scope, limit: 100).size >= 100

    present(@repo.create_state(**@scope, entity_key: ENTITY_KEY, actor_id: @actor, idempotency_key: key, payload: flag))
  end

  def present(row, degraded = TenantDegradedRegistry.new.degraded?(@account.id))
    payload = row.fetch(:payload)
    disabled = row.fetch(:status) == 'disabled' || degraded
    decision = Chartwebprem::RolloutBucket.evaluate(payload, @account.id, @actor, disabled: disabled)
    row.slice(:id, :status, :version, :replayed).merge(payload: payload.slice(*FIELDS), decision: decision)
  end

  def validate(flag)
    raise ValidationError unless %w[production staging development].include?(flag['environment'])
    raise ValidationError unless %w[flag variant].all? { |k| flag[k].is_a?(String) && flag[k].match?(/\A[a-z][a-z0-9_.-]{0,63}\z/) }

    validate_range(flag)
  end

  def validate_range(flag)
    raise ValidationError unless flag['revision'].is_a?(Integer) && flag['revision'].positive?
    raise ValidationError unless flag['basis_points'].is_a?(Integer) && flag['basis_points'].between?(0, 10_000)
    raise ValidationError unless flag['expires'].is_a?(Integer) && flag['expires'].between?(Time.current.to_i + 1, 30.days.from_now.to_i)
  end

  def authenticate(flag, signature)
    secret = ENV.fetch('CHARTWEBPREM_R16_SECRET', '')
    raise CircuitOpenError if secret.strip.bytesize < 32

    expected = Chartwebprem::RuntimePrimitives.hmac_sha256(secret, [CONTRACT, @account.id, *flag.values_at(*FIELDS)])
    raise ValidationError unless signature.is_a?(String) && ActiveSupport::SecurityUtils.secure_compare(expected, signature)
  end
end
