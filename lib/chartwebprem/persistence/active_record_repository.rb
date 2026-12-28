# frozen_string_literal: true

# One authenticated actor, tenant and feature per instance. Serialize writes
# on the account row, including the first audit entry and concurrent retries.
class Chartwebprem::Persistence::ActiveRecordRepository
  include Chartwebprem::RuntimePrimitives

  def initialize(tenant_id:, actor_id:, feature_id:, signing_secret:, retired_keys: [])
    @scope = { tenant_id: tenant_id, feature_id: feature_id }
    @actor_id = actor_id
    @signer = Chartwebprem::AuditSigner.new(current: signing_secret, retired: retired_keys)
  end

  def list_states(page:)
    states.order(created_at: :desc, id: :desc).limit(50).offset((page - 1) * 50)
  end

  def find_state(id)
    states.find(id)
  end

  def create_state(entity_key:, payload:, idempotency_key:)
    digest = Chartwebprem::RuntimePrimitives.sha256_hex([@actor_id, entity_key, canonical(payload)])
    write do
      requests = Chartwebprem::IdempotencyRecord.where(@scope)
      prior = requests.find_by(idempotency_key: idempotency_key)
      next replay(prior, digest) if prior

      state = states.create!(entity_key: entity_key, payload: payload, created_by: @actor_id)
      requests.create!(idempotency_key: idempotency_key, request_digest: digest, state_id: state.id)
      record_change(state, 'create')
      [state, :created]
    end
  end

  def update_state(id:, expected_version:, payload:, status:)
    write do
      state = versioned_state(id, expected_version)
      state.update!(payload: payload, status: status, version: expected_version + 1)
      record_change(state, 'update')
      state
    end
  end

  def delete_state(id:, expected_version:)
    write do
      state = versioned_state(id, expected_version)
      record_change(state, 'delete')
      state.destroy!
    end
  end

  def total_usage
    Chartwebprem::UsageLedger.where(@scope).sum(:units)
  end

  def verify_audit!
    previous = '0' * 64
    entries = Chartwebprem::AuditChainEntry.where(@scope).order(:sequence)
    entries.each.with_index(1) do |row, index|
      raise ConflictError unless row.sequence == index && row.prev_hash == previous && row.entry_hash == hash_for(row)
      raise ConflictError unless @signer.valid?(row.entry_hash, row.signature)

      previous = row.entry_hash
    end
    previous
  end

  private

  def states
    Chartwebprem::StateRecord.where(@scope)
  end

  def write
    Account.transaction do
      account = Account.lock.find(@scope.fetch(:tenant_id))
      membership = account.account_users.lock.find_by!(user_id: @actor_id)
      raise Pundit::NotAuthorizedError unless account.active? && membership.administrator?

      yield
    end
  end

  def replay(prior, digest)
    raise ConflictError unless prior.request_digest == digest

    # Keep a tombstone without the original payload after deletion.
    [states.find_by(id: prior.state_id) || raise(ConflictError), :ok]
  end

  def versioned_state(id, expected_version)
    state = states.lock.find(id)
    raise ConflictError unless state.version == expected_version

    state
  end

  def record_change(state, action)
    Chartwebprem::UsageLedger.create!(**@scope, actor_id: @actor_id, operation: action, units: 1) unless action == 'delete'
    append_audit(state, action)
  end

  def append_audit(state, action)
    entries = Chartwebprem::AuditChainEntry.where(@scope)
    last = entries.order(sequence: :desc).first
    verify_tail!(last) if last
    payload = { 'id' => state.id, 'version' => state.version, 'status' => state.status,
                'digest' => Chartwebprem::RuntimePrimitives.sha256_hex(canonical(state.payload)) }
    row = entries.new(actor_id: @actor_id, action: action, payload: payload, sequence: last&.sequence.to_i + 1,
                      prev_hash: last&.entry_hash || ('0' * 64), created_at: Time.current)
    row.entry_hash = hash_for(row)
    row.signature = @signer.sign(row.entry_hash)
    row.save!
  end

  def verify_tail!(last)
    raise ConflictError unless last.entry_hash == hash_for(last) && @signer.valid?(last.entry_hash, last.signature)
  end

  def hash_for(row)
    fields = [row.tenant_id.to_s, row.feature_id, row.actor_id.to_s, row.action, row.sequence,
              row.prev_hash, row.created_at.utc.iso8601(6), canonical(row.payload)]
    Chartwebprem::RuntimePrimitives.sha256_hex(fields)
  end

  def canonical(value)
    case value
    when Hash then value.sort.to_h.transform_values { |child| canonical(child) }
    when Array then value.map { |child| canonical(child) }
    else value
    end
  end
end
