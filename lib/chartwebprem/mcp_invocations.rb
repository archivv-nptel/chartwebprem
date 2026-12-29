# Reserve an invocation and a stable provider key before making a remote
# call. The bearer credential is never placed in state or in a background job.
class Chartwebprem::McpInvocations
  include Chartwebprem::RuntimePrimitives
  SERVICE = Chartwebprem::Batch3::F12McpGateway

  def initialize(repo, tenant, actor)
    @repo = repo
    @tenant = tenant.to_s
    @actor = actor.to_s
    @scope = { tenant_id: @tenant, feature_id: SERVICE::FEATURE_ID }
    key = ActiveSupport::KeyGenerator.new(Chartwebprem::CompositionRoot.signing_secret!, iterations: 1000).generate_key("mcp.v1.#{@tenant}", 32)
    @cipher = ActiveSupport::MessageEncryptor.new(key, cipher: 'aes-256-gcm', serializer: JSON)
  end

  def list
    @repo.list_states(**@scope, limit: 50).map { |row| summary(row) }
  end

  def show(id)
    row = @repo.find_state(**@scope, id: id)
    summary(row).merge(arguments: open_data(row, 'input'))
  end

  def reserve(key, spec, arguments, destination)
    fingerprint = self.class.fingerprint([spec, arguments, destination])
    previous = @repo.replay_for(key, fingerprint)
    return previous if previous

    payload = spec.slice('name', 'version', 'mutating').merge('destination' => destination, 'request_digest' => fingerprint,
                                                              'phase' => spec['mutating'] ? 'pending_approval' : 'approved')
    payload['input'] = @cipher.encrypt_and_sign(arguments, purpose: "#{fingerprint}.input")
    @repo.create_state(**@scope, actor_id: @actor, entity_key: SERVICE::ENTITY_KEY, payload: payload, idempotency_key: key)
  end

  def decide(id, version, action)
    row = @repo.find_state(**@scope, id: id)
    raise Chartwebprem::McpCapability::Denied if row[:created_by] == @actor
    raise ConflictError unless row[:version] == version && row.dig(:payload, 'phase') == 'pending_approval'

    summary(change(row, 'phase' => action, 'reviewer' => @actor, 'reviewed_at' => Time.current.to_i))
  end

  def claim(row)
    data = row.fetch(:payload)
    raise ConflictError if data['phase'] == 'sending' && row[:updated_at] > 30.seconds.ago
    raise ConflictError unless %w[approved sending].include?(data['phase'])
    raise Chartwebprem::McpCapability::Denied if data['mutating'] && !approval_valid?(data)

    change(row, 'phase' => 'sending')
  end

  def complete(row, result)
    purpose = "#{row.dig(:payload, 'request_digest')}.output"
    change(row, 'phase' => 'executed', 'output' => @cipher.encrypt_and_sign(result, purpose: purpose))
  end

  def fail_call(row, code)
    change(row, 'phase' => 'failed', 'code' => code)
  end

  def summary(row)
    payload = row.fetch(:payload)
    row.slice(:id, :version, :created_by,
              :updated_at).merge(payload.slice('phase', 'name', 'reviewer', 'code')).merge(tool_version: payload['version'])
  end

  def open_data(row, field)
    purpose = "#{row.dig(:payload, 'request_digest')}.#{field}"
    @cipher.decrypt_and_verify(row.dig(:payload, field), purpose: purpose) || raise(ConflictError)
  rescue ActiveSupport::MessageEncryptor::InvalidMessage
    raise ConflictError
  end

  def self.fingerprint(value)
    Digest::SHA256.hexdigest(canonical(value).to_json)
  end

  def self.canonical(value)
    case value
    when Hash then value.sort.to_h.transform_values { |v| canonical(v) }
    when Array then value.map { |v| canonical(v) }
    else value
    end
  end

  private

  def approval_valid?(data)
    return false if data['reviewer'] == @actor || data.fetch('reviewed_at', 0) < 15.minutes.ago.to_i

    AccountUser.administrator.exists?(account_id: @tenant, user_id: data['reviewer'])
  end

  def change(row, values)
    @repo.update_state(**@scope, id: row[:id], expected_version: row[:version], payload: row[:payload].merge(values))
  end
end
