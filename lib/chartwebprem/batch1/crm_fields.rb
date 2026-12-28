module Chartwebprem::Batch1::CrmFields
  private

  def build_signed_payload(account_ref, fields, rules, fingerprint)
    plain, encrypted = partition_and_encrypt_fields(fields)
    core = { 'request_digest' => fingerprint, 'account_ref' => account_ref, 'fields' => plain, 'encrypted_fields' => encrypted, 'rules' => rules }
    core.merge('digest' => Chartwebprem::RuntimePrimitives.hmac_sha256(signing_secret!, canonical_json(core)))
  end

  def merge_signed_payload(existing, fields, rules)
    next_fields = fields.nil? ? existing['fields'] : fields
    next_rules = rules.nil? ? existing['rules'] : validate_rules!(rules)
    plain, encrypted = partition_and_encrypt_fields(next_fields)
    merged_enc = (existing['encrypted_fields'] || {}).merge(encrypted)
    core = { 'request_digest' => existing.fetch('request_digest'), 'account_ref' => existing['account_ref'], 'fields' => plain,
             'encrypted_fields' => merged_enc, 'rules' => next_rules }
    core.merge('digest' => Chartwebprem::RuntimePrimitives.hmac_sha256(signing_secret!, canonical_json(core)))
  end

  def partition_and_encrypt_fields(fields)
    plain = {}
    encrypted = {}
    secret = signing_secret!
    (fields || {}).each do |key, value|
      k = key.to_s.downcase
      if self.class::DEFAULT_SENSITIVE_FIELDS.include?(k)
        encrypted[k] = Chartwebprem::RuntimePrimitives.encrypt_aes_gcm(secret, value.to_s)
      else
        plain[k] = value
      end
    end
    [plain, encrypted]
  end

  def decrypt_fields(encrypted_fields)
    secret = signing_secret!
    (encrypted_fields || {}).transform_values do |envelope|
      Chartwebprem::RuntimePrimitives.decrypt_aes_gcm(secret, envelope)
    end
  end

  def verify_record_digest!(record)
    payload = record[:payload]
    digest = payload['digest'].to_s
    core = payload.except('digest')
    return true if verify_digest(core, digest)

    raise Chartwebprem::RuntimePrimitives::ForbiddenError, "Digest verification failed for profile #{record[:id]}"
  end

  def canonical_json(obj)
    JSON.generate(canonicalize(obj))
  end

  def canonicalize(obj)
    case obj
    when Hash
      obj.stringify_keys.sort.to_h.transform_values { |v| canonicalize(v) }
    when Array
      obj.map { |item| canonicalize(item) }
    else
      obj
    end
  end

  def stringify_keys(hash)
    (hash || {}).transform_keys(&:to_s)
  end
end
