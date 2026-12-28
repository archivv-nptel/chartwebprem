# frozen_string_literal: true

module Chartwebprem::Batch1::SlaTimers
  private

  def compute_timers(input)
    policy = input[:policy]
    fr_due = input[:created_at] + (policy['first_response_minutes'] * 60)
    res_due = input[:created_at] + (policy['resolution_minutes'] * 60)
    fr_rem = input[:first_responded_at] || input[:resolved_at] ? 0 : (fr_due - input[:evaluated_at]).round
    res_rem = input[:resolved_at] ? 0 : (res_due - input[:evaluated_at]).round
    state = resolve_breach_state(input, fr_due, res_due)
    {
      'first_response_due_at' => fr_due.iso8601,
      'resolution_due_at' => res_due.iso8601,
      'first_response_remaining_seconds' => fr_rem,
      'resolution_remaining_seconds' => res_rem,
      'breach_state' => state
    }
  end

  def resolve_breach_state(input, fr_due, res_due)
    finish = input[:resolved_at] || input[:evaluated_at]
    return 'breached' if (input[:first_responded_at] || finish) > fr_due || finish > res_due
    return 'ok' if input[:resolved_at]

    warning_level(input, fr_due, res_due, finish)
  end

  def warning_level(input, fr_due, res_due, finish)
    deadline = input[:first_responded_at] ? res_due : fr_due
    ratio = input[:policy]['warning_threshold_pct'].to_f / 100.0
    elapsed = finish - input[:created_at]
    elapsed >= (deadline - input[:created_at]) * ratio ? 'warning' : 'ok'
  end
end
