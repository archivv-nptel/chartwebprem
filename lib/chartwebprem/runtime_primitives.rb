# frozen_string_literal: true

require 'base64'
require 'digest'
require 'json'
require 'openssl'
require 'securerandom'
require_relative '../chartwebprem'

module Chartwebprem
  # Shared Layer 2 cryptographic, resilience, DAG, CloudEvents, and SSE primitives.
  module RuntimePrimitives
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
      ciphertext = cipher.update(plaintext.to_s) + cipher.final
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
      decipher = OpenSSL::Cipher.new('aes-256-gcm')
      decipher.decrypt
      decipher.key = key
      decipher.iv = Base64.strict_decode64(envelope.fetch('iv'))
      decipher.auth_tag = Base64.strict_decode64(envelope.fetch('tag'))
      decipher.update(Base64.strict_decode64(envelope.fetch('ct'))) + decipher.final
    end

    # Kahn's topological sort DAG cycle validator. Raises ValidationError on cycle.
    def self.validate_dag!(nodes:, edges:)
      node_ids = Array(nodes).map(&:to_s).uniq
      adj = node_ids.each_with_object({}) { |id, h| h[id] = [] }
      in_deg = node_ids.each_with_object({}) { |id, h| h[id] = 0 }

      Array(edges).each do |edge|
        from, to = edge.is_a?(Array) ? [edge[0].to_s, edge[1].to_s] : [(edge[:from] || edge['from']).to_s, (edge[:to] || edge['to']).to_s]
        raise ValidationError, "Unknown DAG node in edge #{from}->#{to}" unless adj.key?(from) && adj.key?(to)

        adj[from] << to
        in_deg[to] += 1
      end

      queue = in_deg.select { |_k, v| v.zero? }.keys
      order = []
      until queue.empty?
        curr = queue.shift
        order << curr
        adj[curr].each do |nxt|
          in_deg[nxt] -= 1
          queue << nxt if in_deg[nxt].zero?
        end
      end

      raise ValidationError, 'Cycle detected in workflow DAG' unless order.length == node_ids.length

      order
    end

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

    # Per-tenant sliding-window circuit breaker (5 failures / 30s).
    class TenantCircuitBreaker
      def initialize(failure_threshold: 5, window_seconds: 30)
        @failure_threshold = failure_threshold
        @window_seconds = window_seconds
        @failures = Hash.new { |h, k| h[k] = [] }
        @mutex = Mutex.new
      end

      def open?(tenant_id, now: Time.now.utc.to_f)
        @mutex.synchronize do
          prune(tenant_id.to_s, now)
          @failures[tenant_id.to_s].length >= @failure_threshold
        end
      end

      def record_failure(tenant_id, now: Time.now.utc.to_f)
        @mutex.synchronize do
          key = tenant_id.to_s
          prune(key, now)
          @failures[key] << now
        end
      end

      def record_success(tenant_id)
        @mutex.synchronize { @failures.delete(tenant_id.to_s) }
      end

      private

      def prune(key, now)
        cutoff = now - @window_seconds
        @failures[key].reject! { |ts| ts < cutoff }
      end
    end

    # Per-tenant adaptive token-bucket rate limiter.
    class TenantRateLimiter
      def initialize(capacity: 120, refill_per_sec: 20.0)
        @capacity = capacity.to_f
        @refill_per_sec = refill_per_sec.to_f
        @buckets = {}
        @mutex = Mutex.new
      end

      def allow?(tenant_id, cost: 1.0, now: Time.now.utc.to_f)
        @mutex.synchronize do
          key = tenant_id.to_s
          bucket = @buckets[key] ||= { tokens: @capacity, last: now }
          elapsed = [now - bucket[:last], 0.0].max
          bucket[:tokens] = [@capacity, bucket[:tokens] + (elapsed * @refill_per_sec)].min
          bucket[:last] = now
          return false if bucket[:tokens] < cost

          bucket[:tokens] -= cost
          true
        end
      end
    end

    # Per-tenant isolated degraded-mode registry (never global).
    class TenantDegradedRegistry
      def initialize
        @degraded = {}
        @mutex = Mutex.new
      end

      def degraded?(tenant_id)
        @mutex.synchronize { @degraded.fetch(tenant_id.to_s, false) }
      end

      def set(tenant_id, enabled)
        @mutex.synchronize { @degraded[tenant_id.to_s] = enabled ? true : false }
      end
    end
  end
end
