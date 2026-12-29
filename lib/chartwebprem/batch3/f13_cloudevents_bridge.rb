# The native policy and its notification share a transaction. The manual
# resync endpoint additionally reserves an immutable audited request key.
class Chartwebprem::Batch3::F13CloudeventsBridge
  include Chartwebprem::RuntimePrimitives

  FEATURE_ID = 'R21-F13'.freeze
  ENTITY_KEY = 'chartwebprem_cloudevents_outbox_f13'.freeze
  EVENT_TYPE = 'com.meridian.r21.r03_cloudevents_durable_workflow_bridge.v1'.freeze
  CONTRACT_VERSION = 'contracts.workflow.cloudevents.v1'.freeze
  EVENT_SOURCE = '/api/v2/chartwebprem/cloudevents-bridge'.freeze

  def self.accounts
    ENV.fetch('CHARTWEBPREM_R03_ACCOUNTS', '').split(',').map(&:strip).grep(/\A[1-9]\d{0,9}\z/).map(&:to_i).uniq
  end

  def self.events(tenant)
    Chartwebprem::OutboxEvent.where(tenant_id: tenant, feature_id: FEATURE_ID, event_type: EVENT_TYPE)
  end

  def self.capture(policy, action)
    return unless accounts.include?(policy.account_id)

    new(policy.account_id).publish(policy, action)
  end

  def initialize(tenant)
    @tenant = tenant
    @events = self.class.events(tenant)
  end

  def enqueue_event(repo:, actor:, policy_id:, key:)
    raise NotFoundError unless self.class.accounts.include?(@tenant)

    Account.transaction do
      account = Account.lock.find(@tenant)
      policy = account.assignment_policies.lock.find(policy_id)
      row = repo.create_state(tenant_id: @tenant, actor_id: actor, feature_id: FEATURE_ID, entity_key: ENTITY_KEY,
                              payload: { 'policy_id' => policy.id }, idempotency_key: key)
      event = row[:replayed] ? @events.find(row[:id]) : publish(policy, 'snapshot', row[:id])
      summary(event).merge(replayed: row[:replayed])
    end
  end

  def publish(policy, change, id = SecureRandom.uuid)
    raise ValidationError unless policy.account_id == @tenant && %w[created updated deleted snapshot].include?(change)

    event = Chartwebprem::RuntimePrimitives.cloud_event(type: EVENT_TYPE, source: EVENT_SOURCE, tenant_id: @tenant,
                                                        subject: "assignment_policies/#{policy.id}", data: policy_data(policy, change))
    event['id'] = id
    payload = { 'event' => event, 'destination' => Chartwebprem::WorkflowReceiver.new.destination }
    @events.create!(id: id, payload: payload, payload_sha256: Chartwebprem::WorkflowReceiver.digest(payload))
  end

  def retry_event(id, version)
    raise NotFoundError unless self.class.accounts.include?(@tenant)

    row = @events.find(id)
    row.with_lock do
      raise ConflictError unless row.status == 'dead' && row.attempts == version

      row.update!(status: 'pending', updated_at: Time.current)
    end
    summary(row)
  end

  def summary(row)
    row.attributes.slice('id', 'status', 'attempts', 'updated_at').merge('subject' => row.payload.dig('event', 'subject'),
                                                                         'receipt' => row.payload['receipt'])
  end

  private

  def policy_data(policy, change)
    { 'contract' => CONTRACT_VERSION, 'operation' => change, 'policy_id' => policy.id, 'enabled' => policy.enabled,
      'revision' => policy.updated_at.iso8601(6) }
  end
end
