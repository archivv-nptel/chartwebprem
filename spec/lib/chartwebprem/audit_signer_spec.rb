require 'rails_helper'

RSpec.describe Chartwebprem::AuditSigner do
  let(:current) { SecureRandom.hex(32) }
  let(:old) { SecureRandom.hex(32) }
  let(:digest) { Digest::SHA256.hexdigest('event') }
  let(:signer) { described_class.new(current: current, retired: [old]) }

  it 'verifies legacy and versioned history but signs only with the active key' do
    previous = described_class.new(current: old)
    expect(signer.valid?(digest, previous.sign(digest))).to be(true)
    expect(signer.valid?(digest, Chartwebprem::RuntimePrimitives.hmac_sha256(old, digest))).to be(true)
    expect(previous.valid?(digest, signer.sign(digest))).to be(false)
    expect(described_class.new(current: current).valid?(digest, signer.sign(digest))).to be(true)
  end

  it 'rejects unknown versions, key IDs, malformed signatures and modified events' do
    signature = signer.sign(digest)
    [nil, '', 'v1:', signature.sub('v1:', 'v2:'), signature.sub(/:[^:]+:/, ':unknown:'), "#{signature}x"].each do |bad|
      expect(signer.valid?(digest, bad)).to be(false)
    end
    expect(signer.valid?('changed', signature)).to be(false)
  end

  it 'rejects malformed, weak, duplicate and unbounded key lists' do
    [nil, {}, [1], [current], [old, old], [' ' * 48], Array.new(17) { SecureRandom.hex(40) }].each do |keys|
      expect { described_class.new(current: current, retired: keys) }.to raise_error(described_class::InvalidKeyring)
    end
  end
end
