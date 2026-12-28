# frozen_string_literal: true

module Chartwebprem::Batch1::SlaInference
  private

  def run_hybrid_engine(tenant_id, input, timers)
    spans = extract_source_spans(input[:source_text])
    degraded = @degraded_registry.degraded?(tenant_id)
    circuit_open = @circuit_breaker.open?("sla-#{tenant_id}")
    return heuristic_decision(input, timers, spans, 'heuristic_fallback', true) if degraded || circuit_open
    return heuristic_decision(input, timers, spans, 'heuristic', false) if @primary_evaluator.nil?

    invoke_primary_with_fallback(tenant_id, input, timers, spans)
  end

  def invoke_primary_with_fallback(tenant_id, input, timers, spans)
    raw, elapsed_ms = Chartwebprem::RuntimePrimitives.measure_ms do
      @primary_evaluator.call(input: input, timers: timers, source_spans: spans)
    end
    raise Chartwebprem::SlaEvaluator::Unavailable if elapsed_ms > self.class::SLA_P95_MS

    result = calibrate_primary_output(raw, input, timers, spans)
    @circuit_breaker.record_success("sla-#{tenant_id}")
    result
  rescue KeyError, URI::InvalidURIError, IOError, SystemCallError, Timeout::Error, OpenSSL::OpenSSLError, SocketError, JSON::ParserError,
         Chartwebprem::SlaEvaluator::Unavailable, Chartwebprem::RuntimePrimitives::ValidationError, Net::ProtocolError
    @circuit_breaker.record_failure("sla-#{tenant_id}")
    heuristic_decision(input, timers, spans, 'heuristic_fallback', true)
  end

  def calibrate_primary_output(raw, input, _timers, spans)
    data = stringify_keys(raw)
    tier = data.fetch('escalation_tier').to_s.upcase
    raise Chartwebprem::RuntimePrimitives::ValidationError unless self.class::ESCALATION_TIERS.include?(tier) && data['confidence'].is_a?(Numeric)

    confidence = clamp_confidence(data.fetch('confidence'))
    {
      escalation_tier: tier,
      routing_target: input[:policy]['routing_targets'].fetch(tier, self.class::DEFAULT_ROUTING_TARGETS[tier]),
      confidence: confidence,
      source_spans: spans,
      engine_mode: 'r38_structured_output',
      fallback_used: false
    }
  end

  def heuristic_decision(input, timers, spans, mode, fallback_used)
    tier = determine_tier(input, timers)
    base_conf = spans.any? { |s| s['matched_keyword'] } ? 0.82 : 0.64
    base_conf += 0.1 if timers['breach_state'] == 'breached'
    {
      escalation_tier: tier,
      routing_target: input[:policy]['routing_targets'].fetch(tier, self.class::DEFAULT_ROUTING_TARGETS[tier]),
      confidence: clamp_confidence(base_conf),
      source_spans: spans,
      engine_mode: mode,
      fallback_used: fallback_used
    }
  end

  def determine_tier(input, timers)
    downcased = input[:source_text].downcase
    return 'EXECUTIVE' if matched_any?(downcased, 'EXECUTIVE')
    return 'L3' if matched_any?(downcased, 'L3') || (timers['breach_state'] == 'breached' && input[:policy]['priority'] == 'critical')
    return 'L2' if matched_any?(downcased, 'L2') || %w[breached warning].include?(timers['breach_state'])

    'L1'
  end

  def matched_any?(text, tier)
    self.class::TIER_KEYWORDS.fetch(tier, []).any? { |kw| text.include?(kw) }
  end

  def extract_source_spans(source_text)
    spans = []
    downcased = source_text.downcase
    self.class::ESCALATION_TIERS.each do |tier|
      self.class::TIER_KEYWORDS.fetch(tier, []).each do |keyword|
        idx = downcased.index(keyword)
        next unless idx

        spans << build_span(source_text, idx, idx + keyword.length, keyword)
        break if spans.length >= 4
      end
    end
    spans << build_span(source_text, 0, [source_text.length, 64].min, nil) if spans.empty?
    spans
  end

  def build_span(source_text, start_off, end_off, keyword)
    excerpt = source_text[start_off...end_off].to_s
    {
      'start_offset' => start_off,
      'end_offset' => end_off,
      'excerpt' => excerpt,
      'sha256' => Chartwebprem::RuntimePrimitives.sha256_hex(excerpt),
      'matched_keyword' => keyword
    }
  end
end
