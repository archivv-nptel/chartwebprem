# frozen_string_literal: true

module Chartwebprem::Batch1::MessageChecksum
  def ingest_chunked(body:, expected_sha256: nil)
    raw = body.to_s
    byte_size = raw.bytesize
    raise Chartwebprem::RuntimePrimitives::ValidationError, 'Message body cannot be empty' if byte_size.zero?

    if byte_size > self.class::MAX_PAYLOAD_BYTES
      raise Chartwebprem::RuntimePrimitives::ValidationError,
            "Payload exceeds #{self.class::MAX_PAYLOAD_BYTES} bytes"
    end

    digest, chunks = stream_sha256_chunks(raw, byte_size)
    verify_checksum!(digest, expected_sha256)
    { sha256: digest, bytes: byte_size, chunks: chunks, batch_size: @batch_size }
  end

  private

  def stream_sha256_chunks(raw, byte_size)
    hasher = Digest::SHA256.new
    offset = 0
    chunks = 0
    while offset < byte_size
      hasher.update(raw.byteslice(offset, @chunk_bytes))
      offset += @chunk_bytes
      chunks += 1
    end
    [hasher.hexdigest, chunks]
  end

  def verify_checksum!(actual, expected)
    target = expected.to_s.strip.downcase
    return if target.empty?

    valid = actual.bytesize == target.bytesize && OpenSSL.fixed_length_secure_compare(actual, target)
    raise Chartwebprem::RuntimePrimitives::ValidationError, 'Payload SHA-256 checksum mismatch' unless valid
  end
end
