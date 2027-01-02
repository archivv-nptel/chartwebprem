# frozen_string_literal: true

require 'openssl'
require 'digest'
require 'json'

# The offline packer and the control plane share this wire format.
class Chartwebprem::SovereignManifest
  class Invalid < StandardError; end

  FORMAT = 'internal.core.v1'
  FILES = %w[images.tar chart.tgz compose.yaml migrations.sql].freeze
  PIN = %r{\A[a-z0-9][a-z0-9.:/_-]{0,200}@sha256:[a-f0-9]{64}\z}
  VERSION = /\Av?\d{1,6}\.\d{1,6}\.\d{1,6}(?:-[a-z0-9._-]{1,36})?\z/
  DIGEST = /\A[a-f0-9]{64}\z/

  def initialize(tenant, secret)
    raise Invalid unless secret.is_a?(String) && secret.bytesize >= 32

    @tenant = tenant.to_s
    @secret = secret
  end

  def validate_images(images)
    raise Invalid unless images.is_a?(Array) && images.length.between?(1, 64)
    raise Invalid unless images.all? { |image| image.is_a?(String) && PIN.match?(image) }
    raise Invalid unless images == images.uniq.sort
  end

  def pack(version, images, checksums)
    body = { 'version' => version, 'images' => images, 'files' => checksums }
    validate(body)
    seal('release', body)
  end

  def verify(envelope)
    data = open_envelope(envelope, 'release')
    validate(data)
    data
  end

  def plan(digest, action, revision)
    raise Invalid unless %w[apply rollback].include?(action) && DIGEST.match?(digest)

    seal('plan', { 'digest' => digest, 'action' => action, 'revision' => revision })
  end

  def checkpoint(current, previous, checksum, target)
    seal('checkpoint', { 'current' => current, 'previous' => previous, 'checksum' => checksum, 'target' => target })
  end

  def receipt(plan, elapsed_ms)
    raise Invalid unless elapsed_ms.is_a?(Integer) && elapsed_ms.positive?

    seal('receipt', open_envelope(plan, 'plan').merge('elapsed_ms' => elapsed_ms))
  end

  def verify_receipt(receipt, plan)
    record = open_envelope(receipt, 'receipt')
    raise Invalid unless record.except('elapsed_ms') == open_envelope(plan, 'plan')
    raise Invalid unless record['elapsed_ms'].is_a?(Integer) && record['elapsed_ms'].positive?

    record['elapsed_ms']
  end

  def open_envelope(envelope, kind)
    raise Invalid unless envelope.is_a?(Hash) && envelope.keys.sort == %w[data kind signature tenant_id version]
    raise Invalid unless envelope.values_at('tenant_id', 'kind', 'version') == [@tenant, kind, FORMAT]
    raise Invalid unless envelope['data'].is_a?(Hash) && envelope['signature'].is_a?(String)

    authenticate!(envelope, kind)
    envelope.fetch('data')
  end

  private

  def authenticate!(envelope, kind)
    expected = seal(kind, envelope['data']).fetch('signature')
    raise Invalid unless envelope['signature'].bytesize == expected.bytesize && OpenSSL.fixed_length_secure_compare(envelope['signature'], expected)
  end

  def validate(data)
    raise Invalid unless data.keys.sort == %w[files images version] && data['version'].is_a?(String) && VERSION.match?(data['version'])

    validate_images(data['images'])
    validate_files(data['files'])
  end

  def validate_files(files)
    raise Invalid unless files.is_a?(Hash) && files.keys.sort == FILES.sort
    raise Invalid unless files.values.all? { |digest| digest.is_a?(String) && DIGEST.match?(digest) }
  end

  def seal(kind, data)
    payload = { 'tenant_id' => @tenant, 'version' => FORMAT, 'kind' => kind, 'data' => data }
    canonical = payload.sort.to_h.merge('data' => data.sort.to_h)
    canonical['data']['files'] = data['files'].sort.to_h if data['files'].is_a?(Hash)
    payload.merge('signature' => OpenSSL::HMAC.hexdigest('SHA256', @secret, JSON.generate(canonical)))
  end
end
