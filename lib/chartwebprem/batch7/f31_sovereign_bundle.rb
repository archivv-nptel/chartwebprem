# frozen_string_literal: true

class Chartwebprem::Batch7::F31SovereignBundle
  include Chartwebprem::RuntimePrimitives

  FEATURE_ID = 'R21-F31'
  ENTITY = 'chartwebprem_deployment_release_meta_f31'
  EVENT = 'com.meridian.r21.air_gapped_sovereign_docker_helm_bundle.v1'

  def initialize(repo:, account:, user:)
    @repo = repo
    @user = user
    @account = account
    @scope = { tenant_id: account.id, feature_id: FEATURE_ID }
  end

  def list
    @repo.list_states(**@scope, limit: 30).map { |row| present(row) }
  end

  def register(manifest, key)
    enabled!
    release = signer.verify(manifest)
    digest = Digest::SHA256.hexdigest(manifest.fetch('signature'))
    @account.with_lock do
      prior = @repo.replay_for(key, digest)
      return present(prior).merge(replayed: true) if prior

      ensure_unique!(release.fetch('version'))
      data = { 'release' => release, 'request_digest' => digest, 'stage' => 'verified' }
      row = @repo.create_state(**@scope, actor_id: @user.id, entity_key: "#{ENTITY}:#{release['version']}", payload: data, idempotency_key: key)
      present(row).merge(replayed: false)
    end
  rescue Chartwebprem::SovereignManifest::Invalid, ArgumentError
    raise ValidationError
  end

  def transition(id, version, input)
    enabled!
    row = @repo.find_state(**@scope, id: id)
    raise ConflictError unless row[:version] == version

    data = row[:payload]
    changes = input.key?('receipt') ? complete(data, input['receipt']) : prepare(row, input['action'])
    present(@repo.update_state(**@scope, id: id, expected_version: version, payload: data.merge(changes)))
  rescue Chartwebprem::SovereignManifest::Invalid
    raise ValidationError
  end

  def remove(id, version)
    row = @repo.find_state(**@scope, id: id)
    raise ConflictError unless row[:payload]['stage'] == 'verified'

    @repo.delete_state(**@scope, id: id, expected_version: version)
  end

  private

  def ensure_unique!(version)
    previous = @repo.list_states(**@scope, limit: 1, filter: { release: { version: version } })
    raise ConflictError if previous.any?
  end

  def enabled!
    raise CircuitOpenError unless ENV['CHARTWEBPREM_AIRGAP_ENABLED'] == 'true'
  end

  def signer
    secret = ENV.fetch("CHARTWEBPREM_AIRGAP_KEY_#{@account.id}", nil)
    raise CircuitOpenError unless secret.to_s.bytesize >= 32

    Chartwebprem::SovereignManifest.new(@account.id, secret)
  end

  def prepare(row, action)
    data = row[:payload]
    raise ValidationError unless %w[apply rollback].include?(action)
    raise ConflictError if data['stage'] == 'pending' || (action == 'rollback' && data['stage'] != 'applied')

    plan = signer.plan(data.fetch('request_digest'), action, "#{row[:id]}:#{row[:version]}")
    { 'stage' => 'pending', 'plan' => plan, 'elapsed_ms' => nil }
  end

  def complete(data, receipt)
    raise ConflictError unless data['stage'] == 'pending'

    elapsed = signer.verify_receipt(receipt, data['plan'])
    stage = data['plan'].dig('data', 'action') == 'apply' ? 'applied' : 'rolled_back'
    { 'stage' => stage, 'plan' => nil, 'elapsed_ms' => elapsed }
  end

  def present(row)
    data = row[:payload]
    elapsed = data['elapsed_ms']
    event = { type: EVENT, specversion: '1.0', source: "/accounts/#{@account.id}/releases", id: "#{row[:id]}:#{row[:version]}" }
    row.slice(:id, :version).merge(data.slice('stage', 'release', 'plan', 'elapsed_ms')).merge(event: event, sla_met: elapsed && elapsed < 90_000)
  end
end
