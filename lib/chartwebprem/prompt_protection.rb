module Chartwebprem::PromptProtection
  SSN_PATTERN = /\b\d{3}-\d{2}-\d{4}\b/
  CARD_PATTERN = /\b(?:\d[ -]*?){13,19}\b/
  EMAIL_PATTERN = /\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b/
  API_KEY_PATTERNS = [
    /sk-[A-Za-z0-9_-]{8,}/,
    /ghp_[A-Za-z0-9]{16,}/,
    /AKIA[0-9A-Z]{16}/,
    /\bBearer\s+[^\s,;]+/i, /github_pat_[A-Za-z0-9_]+/i
  ].freeze

  def protect(text, mode)
    scan_and_enforce_dlp(text: text, dlp_mode: mode).fetch(:sanitized_text).gsub(/(\[REDACTED:[A-Z_]+):[a-f0-9]{12}\]/, '\1]')
  end

  private

  def scan_and_enforce_dlp(text:, dlp_mode:)
    findings = []
    raise Chartwebprem::RuntimePrimitives::ValidationError unless text.is_a?(String) && text.present? && text.bytesize <= 16_384

    sanitized = text.unicode_normalize(:nfkc).gsub(/\p{Cf}/, '')

    API_KEY_PATTERNS.each do |pattern|
      sanitized = redact_matches(sanitized, pattern, 'API_KEY', findings)
    end
    sanitized = redact_matches(sanitized, SSN_PATTERN, 'SSN', findings)
    sanitized = redact_luhn_cards(sanitized, findings)
    sanitized = redact_matches(sanitized, EMAIL_PATTERN, 'EMAIL', findings)

    if dlp_mode == 'block' && !findings.empty?
      types = findings.pluck('type').uniq.join(', ')
      raise Chartwebprem::RuntimePrimitives::ValidationError, "DLP blocked sensitive payload (#{types})"
    end

    { sanitized_text: sanitized, findings: findings }
  end

  def redact_matches(text, pattern, type, findings)
    text.gsub(pattern) do |match|
      fp = Chartwebprem::RuntimePrimitives.sha256_hex(match)[0, 12]
      findings << { 'type' => type, 'sha256_prefix' => fp }
      "[REDACTED:#{type}:#{fp}]"
    end
  end

  def redact_luhn_cards(text, findings)
    text.gsub(CARD_PATTERN) do |match|
      digits = match.gsub(/\D/, '')
      if digits.length.between?(13, 19) && luhn_valid?(digits)
        fp = Chartwebprem::RuntimePrimitives.sha256_hex(match)[0, 12]
        findings << { 'type' => 'CREDIT_CARD', 'sha256_prefix' => fp }
        "[REDACTED:CREDIT_CARD:#{fp}]"
      else
        match
      end
    end
  end

  def luhn_valid?(digits)
    sum = 0
    digits.chars.reverse.each_with_index do |ch, idx|
      n = ch.to_i
      if idx.odd?
        n *= 2
        n -= 9 if n > 9
      end
      sum += n
    end
    (sum % 10).zero?
  end
end
