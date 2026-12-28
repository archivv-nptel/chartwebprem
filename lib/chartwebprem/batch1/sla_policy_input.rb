# frozen_string_literal: true

module Chartwebprem::Batch1::SlaPolicyInput
  private

  def build_policy_payload(raw_params)
    params = stringify_keys(raw_params)
    name = params['name'].to_s.strip
    raise Chartwebprem::RuntimePrimitives::ValidationError, 'name is required' if name.empty?

    fr_min = positive_int!(params['first_response_minutes'], 'first_response_minutes')
    res_min = positive_int!(params['resolution_minutes'], 'resolution_minutes')
    raise Chartwebprem::RuntimePrimitives::ValidationError, 'resolution_minutes must be >= first_response_minutes' if res_min < fr_min

    warn_pct = validate_warning_pct(params.fetch('warning_threshold_pct', 80))
    {
      'record_type' => 'sla_policy',
      'name' => name,
      'priority' => priority_value(params),
      'first_response_minutes' => fr_min,
      'resolution_minutes' => res_min,
      'warning_threshold_pct' => warn_pct,
      'routing_targets' => normalize_routing_targets(params['routing_targets'])
    }
  end

  def priority_value(params)
    priority = params['priority'].to_s.downcase
    unless self.class::VALID_PRIORITIES.include?(priority)
      raise Chartwebprem::RuntimePrimitives::ValidationError,
            "priority must be one of: #{self.class::VALID_PRIORITIES.join(', ')}"
    end
    priority
  end

  def positive_int!(value, field)
    parsed = Integer(value)
    raise Chartwebprem::RuntimePrimitives::ValidationError, "#{field} must be a positive integer" unless parsed.positive?

    parsed
  rescue ArgumentError, TypeError
    raise Chartwebprem::RuntimePrimitives::ValidationError, "#{field} must be a positive integer"
  end

  def validate_warning_pct(value)
    parsed = Float(value)
    raise Chartwebprem::RuntimePrimitives::ValidationError, 'warning_threshold_pct must be between 1 and 99' unless parsed.between?(1.0, 99.0)

    parsed.round(2)
  rescue ArgumentError, TypeError
    raise Chartwebprem::RuntimePrimitives::ValidationError, 'warning_threshold_pct must be numeric'
  end

  def normalize_routing_targets(raw_targets)
    return self.class::DEFAULT_ROUTING_TARGETS.dup unless raw_targets.is_a?(Hash)

    merged = self.class::DEFAULT_ROUTING_TARGETS.dup
    raw_targets.each do |tier, target|
      key = tier.to_s.upcase
      merged[key] = target.to_s.strip if self.class::ESCALATION_TIERS.include?(key) && !target.to_s.strip.empty?
    end
    merged
  end

  def validate_evaluation_input(tenant_id, raw_params)
    params = stringify_keys(raw_params)
    source_text = params['source_text'].to_s
    raise Chartwebprem::RuntimePrimitives::ValidationError, 'source_text is required' if source_text.strip.empty?

    policy = resolve_policy_for_eval(tenant_id, params)
    {
      policy_id: params['policy_id']&.to_s,
      policy: policy,
      source_text: source_text,
      created_at: parse_time!(params['created_at'], 'created_at'),
      evaluated_at: params['evaluated_at'] ? parse_time!(params['evaluated_at'], 'evaluated_at') : Time.now.utc,
      first_responded_at: optional_time(params['first_responded_at'], 'first_responded_at'),
      resolved_at: optional_time(params['resolved_at'], 'resolved_at')
    }
  end

  def resolve_policy_for_eval(tenant_id, params)
    return get_policy(tenant_id: tenant_id, id: params['policy_id'])[:payload] if params['policy_id'].to_s != ''

    {
      'priority' => self.class::VALID_PRIORITIES.include?(params['priority'].to_s.downcase) ? params['priority'].to_s.downcase : 'medium',
      'first_response_minutes' => positive_int!(params.fetch('first_response_minutes', 60), 'first_response_minutes'),
      'resolution_minutes' => positive_int!(params.fetch('resolution_minutes', 240), 'resolution_minutes'),
      'warning_threshold_pct' => validate_warning_pct(params.fetch('warning_threshold_pct', 80)),
      'routing_targets' => normalize_routing_targets(params['routing_targets'])
    }
  end

  def parse_time!(value, field)
    return value.utc if value.is_a?(Time)
    raise Chartwebprem::RuntimePrimitives::ValidationError, "#{field} is required" if value.to_s.strip.empty?

    Time.iso8601(value.to_s).utc
  rescue ArgumentError
    raise Chartwebprem::RuntimePrimitives::ValidationError, "#{field} must be a valid ISO-8601 timestamp"
  end

  def optional_time(value, field)
    return nil if value.nil? || value.to_s.strip.empty?

    parse_time!(value, field)
  end
end
