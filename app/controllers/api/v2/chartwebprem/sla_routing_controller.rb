class Api::V2::Chartwebprem::SlaRoutingController < Api::V2::Chartwebprem::OperationsController
  FEATURE = 'R21-F04'.freeze
  REQUIRED = %w[name priority first_response_minutes resolution_minutes].freeze
  POLICY = (REQUIRED + %w[warning_threshold_pct routing_targets]).freeze
  EVALUATION = %w[policy_id source_text created_at evaluated_at first_responded_at resolved_at].freeze

  def index
    rows = service.list_policies(tenant_id: principal[:tenant_id])
    render json: { policies: rows, count: rows.length }
  end

  def show
    render json: service.get_policy(tenant_id: principal[:tenant_id], id: record_id)
  end

  def create
    render_created(service.create_policy(**principal, params: policy(fields(POLICY, REQUIRED)), idempotency_key: key))
  end

  def update
    expected = version
    render json: service.update_policy(**principal, id: record_id, expected_version: expected, params: policy(fields(POLICY)))
  end

  def evaluate
    attrs = fields(EVALUATION, %w[policy_id source_text created_at])
    attrs.each { |field, value| validate_text(value, field == 'source_text' ? 16_384 : 64) }
    render_created(service.evaluate_escalation(**principal, params: attrs, idempotency_key: key))
  end

  def watch
    revision = version
    display = fields(%w[conversation_id], %w[conversation_id]).fetch('conversation_id')
    raise ValidationError unless display.is_a?(Integer) && display.positive?

    ticket = Current.account.conversations.find_by!(display_id: display)
    authorize ticket, :show?
    watcher = ::Chartwebprem::SlaWatch.new(Current.account, Current.account_user.user)
    render_created(watcher.schedule(ticket, record_id, revision, key))
  end

  def destroy
    remove_policy
  end

  private

  def remove_policy
    service.get_policy(tenant_id: principal[:tenant_id], id: record_id)
    remove
  end

  def policy(attrs)
    attrs.slice('name', 'priority').each_value { |v| validate_text(v, 120) }
    attrs.slice('first_response_minutes', 'resolution_minutes', 'warning_threshold_pct').each_value do |v|
      raise ValidationError unless v.is_a?(Integer) && v.between?(1, 525_600)
    end
    validate_targets(attrs.fetch('routing_targets', {}))
    attrs
  end

  def validate_targets(targets)
    raise ValidationError unless targets.is_a?(Hash) && (targets.keys - ::Chartwebprem::Batch1::F04SlaRouting::ESCALATION_TIERS).empty?

    targets.each_value { |value| validate_text(value, 128) }
  end

  def service
    @service ||= ::Chartwebprem::Batch1::F04SlaRouting.new(repository: repository,
                                                           primary_evaluator: ::Chartwebprem::SlaEvaluator.new(Current.account))
  end
end
