# frozen_string_literal: true

require 'base64'
require 'digest'
require 'json'
require 'openssl'
require 'securerandom'
require_relative '../chartwebprem'

module Chartwebprem::RuntimePrimitives
  class ValidationError < StandardError; end
  class ConflictError < StandardError; end
  class RateLimitError < StandardError; end
  class CircuitOpenError < StandardError; end
  class NotFoundError < StandardError; end
  class ForbiddenError < StandardError; end
  class AuthorizationError < ForbiddenError; end

  # Real SHA-256 hex digest (zero MD5/FNV-1a).
  def self.sha256_hex(data)
    Digest::SHA256.hexdigest(data.is_a?(String) ? data : JSON.generate(data))
  end

  # Real HMAC-SHA256 hex digest.
  def self.hmac_sha256(secret, data)
    raise ArgumentError, 'Signing secret must be at least 32 bytes' if secret.to_s.bytesize < 32

    OpenSSL::HMAC.hexdigest('SHA256', secret, data.is_a?(String) ? data : JSON.generate(data))
  end

  # Real AES-256-GCM authenticated encryption.
  def self.encrypt_aes_gcm(secret, plaintext)
    raise ArgumentError, 'Encryption secret must be at least 32 bytes' if secret.to_s.bytesize < 32

    key = Digest::SHA256.digest(secret)
    cipher = OpenSSL::Cipher.new('aes-256-gcm')
    cipher.encrypt
    iv = cipher.random_iv
    cipher.key = key
    ciphertext = (plaintext.to_s.empty? ? ''.b : cipher.update(plaintext.to_s)) + cipher.final
    tag = cipher.auth_tag
    {
      'alg' => 'AES-256-GCM',
      'iv' => Base64.strict_encode64(iv),
      'tag' => Base64.strict_encode64(tag),
      'ct' => Base64.strict_encode64(ciphertext)
    }
  end

  # Real AES-256-GCM authenticated decryption.
  def self.decrypt_aes_gcm(secret, envelope)
    raise ArgumentError, 'Encryption secret must be at least 32 bytes' if secret.to_s.bytesize < 32

    key = Digest::SHA256.digest(secret)
    tag = authentication_tag(envelope)

    decipher = OpenSSL::Cipher.new('aes-256-gcm')
    decipher.decrypt
    decipher.key = key
    decipher.iv = Base64.strict_decode64(envelope.fetch('iv'))
    decipher.auth_tag = tag
    ciphertext = Base64.strict_decode64(envelope.fetch('ct'))
    (ciphertext.empty? ? ''.b : decipher.update(ciphertext)) + decipher.final
  end

  def self.authentication_tag(envelope)
    tag = Base64.strict_decode64(envelope.fetch('tag'))
    raise ValidationError unless envelope.fetch('alg') == 'AES-256-GCM' && tag.bytesize == 16

    tag
  end

  def self.validate_dag!(nodes:, edges:)
    Chartwebprem::Workflow.validate_dag!(nodes: nodes, edges: edges)
  end
  private_class_method :authentication_tag

  # CloudEvents 1.0 compliant envelope builder.
  def self.cloud_event(type:, source:, subject:, tenant_id:, data:)
    {
      'specversion' => '1.0',
      'id' => SecureRandom.uuid,
      'type' => type.to_s,
      'source' => source.to_s,
      'subject' => subject.to_s,
      'time' => Time.now.utc.iso8601,
      'datacontenttype' => 'application/json',
      'tenantid' => tenant_id.to_s,
      'data' => data
    }
  end

  # Server-Sent Events (SSE) wire formatter.
  def self.format_sse(event:, data:, id: nil)
    raise ValidationError if [event, id].any? { |field| field.to_s.match?(/[\r\n\0]/) }

    lines = []
    lines << "id: #{id}" if id
    lines << "event: #{event}"
    lines << "data: #{JSON.generate(data)}"
    "#{lines.join("\n")}\n\n"
  end

  # Server-measured monotonic latency helper (milliseconds).
  def self.measure_ms
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    result = yield
    elapsed_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000.0).round(3)
    [result, elapsed_ms]
  end
end
