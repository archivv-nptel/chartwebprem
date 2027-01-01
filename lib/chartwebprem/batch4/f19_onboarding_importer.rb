class Chartwebprem::Batch4::F19OnboardingImporter
  include Chartwebprem::RuntimePrimitives

  FEATURE_ID = 'R21-F19'.freeze
  ENTITY_KEY = 'chartwebprem_onboarding_progress_f19'.freeze
  EVENT_TYPE = 'com.meridian.r21.zero_friction_importer_interactive_templates.v1'.freeze
  TEMPLATES = {
    'saas_support' => { 'label' => 'SaaS support', 'fields' => %w[email name external_id] },
    'ecommerce_helpdesk' => { 'label' => 'E-commerce orders', 'fields' => %w[buyer_email buyer_name customer_id] },
    'b2b_enterprise' => { 'label' => 'Enterprise accounts', 'fields' => %w[work_email full_name crm_id] }
  }.freeze
  CHUNK_SIZE = 20

  def initialize(repo:, account:, actor_id:)
    @account = account
    @actor = actor_id
    @repo = repo
    @scope = { tenant_id: account.id, feature_id: FEATURE_ID }
  end

  def list
    rows = @repo.list_states(**@scope, limit: 100)
    inboxes = @account.inboxes.where(channel_type: %w[Channel::WebWidget Channel::Api]).order(:id).pluck(:id, :name)
    catalog = degraded? ? TEMPLATES.slice('saas_support') : TEMPLATES
    { items: rows.map { |row| visible(row) }, inboxes: inboxes, templates: catalog, degraded: degraded? }
  end

  def get(id)
    visible(@repo.find_state(**@scope, id: id))
  end

  def dry_run(data)
    source(data).summary
  end

  def create(data, key)
    raise CircuitOpenError if degraded?

    upload = source(data)
    raise ValidationError if upload.errors.any?

    payload = draft(data, upload)
    @account.with_lock do
      prior = @repo.replay_for(key, payload.fetch('request_digest'))
      next envelope(prior) if prior

      payload['upload'] = Chartwebprem::RuntimePrimitives.encrypt_aes_gcm(cipher_key(payload), upload.rows.to_json)
      record = @repo.create_state(**@scope, actor_id: @actor, entity_key: ENTITY_KEY, payload: payload, idempotency_key: key)
      envelope(record)
    end
  end

  def transition(id, version, action)
    @account.with_lock do
      row = @repo.find_state(**@scope, id: id)
      raise ConflictError unless row[:version] == version

      payload = row[:payload]
      transition_stage(payload, action)
      save(row, payload)
    end
  end

  def discard(id, version)
    @account.with_lock do
      row = @repo.find_state(**@scope, id: id)
      raise ConflictError if row[:version] != version || row.dig(:payload, 'stage') == 'running'

      rollback_samples(row[:payload]) if row.dig(:payload, 'sample')
      @repo.delete_state(**@scope, id: id, expected_version: version)
    end
  end

  def process_chunk(id, version)
    @account.with_lock do
      row = @repo.find_state(**@scope, id: id)
      next unless row[:version] == version && row.dig(:payload, 'stage') == 'running'
      raise ForbiddenError unless row.dig(:payload, 'operator') == @actor

      result = run_chunk(row[:payload])
      save(row, result)
    end
  end

  private

  def source(data)
    template = data['template_key']
    raise ValidationError unless TEMPLATES.key?(template) && data['inbox_id'].is_a?(Integer)
    raise CircuitOpenError if degraded? && template != 'saas_support'

    Chartwebprem::ImportContacts.new(@account, data['inbox_id'])
    verify_graph(data['custom_graph']) if data.key?('custom_graph')
    Chartwebprem::ImportSource.new(data, template)
  end

  def verify_graph(graph)
    raise ValidationError unless graph.is_a?(Hash) && graph.keys.sort == %w[edges nodes]

    Chartwebprem::RuntimePrimitives.validate_dag!(nodes: graph['nodes'], edges: graph['edges'])
  end

  def draft(data, upload)
    plan = data.slice('inbox_id', 'template_key')
    plan['graph_sha256'] = Digest::SHA256.hexdigest(data['custom_graph'].to_json)
    plan.merge!(upload.summary)
    plan.merge('stage' => 'validated', 'cursor' => 0, 'samples' => [], 'request_digest' => Digest::SHA256.hexdigest(plan.to_json))
  end

  def cipher_key(payload)
    purpose = ['onboarding', @account.id, payload.fetch('request_digest')].to_json
    Chartwebprem::RuntimePrimitives.hmac_sha256(Rails.application.secret_key_base, purpose)
  end

  def transition_stage(payload, action)
    case action
    when 'start'
      raise CircuitOpenError if degraded?
      raise ConflictError unless %w[validated paused interrupted].include?(payload['stage'])

      payload.merge!('stage' => 'running', 'operator' => @actor)
    when 'pause'
      raise ConflictError unless payload['stage'] == 'running'

      payload['stage'] = 'paused'
    else
      raise ValidationError
    end
  end

  def run_chunk(payload)
    return payload.merge('stage' => 'paused') if degraded?

    changed = payload.deep_dup
    Account.transaction(requires_new: true) { write_contacts(changed) }
    changed
  rescue ConflictError, NotFoundError, ValidationError, OpenSSL::Cipher::CipherError, JSON::ParserError
    payload.merge('stage' => 'interrupted')
  end

  def write_contacts(payload)
    importer = Chartwebprem::ImportContacts.new(@account, payload.fetch('inbox_id'))
    data = Chartwebprem::RuntimePrimitives.decrypt_aes_gcm(cipher_key(payload), payload.fetch('upload'))
    raise ValidationError unless Digest::SHA256.hexdigest(data) == payload.fetch('batch_sha256')

    JSON.parse(data).drop(payload['cursor']).first(CHUNK_SIZE).each do |row|
      result = importer.import(row, sample: payload['sample'], template: payload['template_key'])
      payload['samples'] << result if payload['sample']
      payload['cursor'] += 1
    end
    return unless payload['cursor'] == payload['valid_count']

    payload['stage'] = 'imported'
    payload.delete('upload')
  end

  def rollback_samples(payload)
    return if payload['samples'].empty?

    importer = Chartwebprem::ImportContacts.new(@account, payload.fetch('inbox_id'))
    payload['samples'].each { |entry| importer.remove_sample(entry) }
  end

  def degraded?
    Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new.degraded?(@account.id)
  end

  def save(row, payload)
    result = @repo.update_state(**@scope, id: row[:id], payload: payload, expected_version: row[:version])
    envelope(result)
  end

  def visible(row)
    row.slice(:id, :version, :updated_at).merge(payload: row[:payload].except('upload', 'operator', 'samples', 'request_digest'))
  end

  def envelope(row)
    event = Chartwebprem::RuntimePrimitives.cloud_event(type: EVENT_TYPE, source: '/api/v2/chartwebprem/onboarding-importer',
                                                        subject: row[:id], tenant_id: @account.id, data: row[:payload].slice('stage', 'cursor'))
    event['id'] = "#{row[:id]}-#{row[:version]}"
    event['time'] = row[:updated_at].utc.iso8601
    { record: visible(row), event: event, replayed: row.fetch(:replayed, false) }
  end
end
