require 'rails_helper'

RSpec.describe Chartwebprem::Batch4::F18E2eeVault do
  let(:rsa) { OpenSSL::PKey::RSA.generate(2048) }
  let(:ciphertext) { SecureRandom.random_bytes(96) }
  let(:verifier) { Chartwebprem::VaultPackage.new(42, 7) }
  let(:claims) do
    { 'iss' => 'R08', 'aud' => 'R21', 'sub' => '7', 'tenant_id' => '42', 'purpose' => Chartwebprem::VaultPackage::PURPOSE, 'epoch' => 1,
      'vault_id' => SecureRandom.uuid, 'version' => 1, 'sha256' => Digest::SHA256.hexdigest(ciphertext), 'iat' => Time.current.to_i,
      'exp' => 1.minute.from_now.to_i }
  end
  let(:errors) { Chartwebprem::RuntimePrimitives }

  around { |example| with_modified_env('CHARTWEBPREM_R08_SIGNING_PUBLIC_KEY' => rsa.public_key.to_pem) { example.run } }

  def sealed(changes = {})
    { 'ciphertext' => Base64.strict_encode64(ciphertext), 'attestation' => JWT.encode(claims.merge(changes), rsa, 'RS256') }
  end

  it 'binds every field required by the R08 envelope' do
    expect(described_class::CONTRACT_VERSION).to eq('contracts.auth.rebac.grpc.v1')
    expect(verifier.verify(sealed)).to include(claims.slice('epoch', 'version', 'vault_id', 'sha256'))
    %w[iss aud sub tenant_id purpose sha256].each do |field|
      expect { verifier.verify(sealed(field => 'wrong')) }.to raise_error(errors::ForbiddenError)
    end
  end

  it 'rejects malformed packages and invalid versions' do
    invalid = [nil, {}, sealed.merge('plaintext' => 'no'), sealed.merge('ciphertext' => '%%%'), sealed('version' => 0),
               sealed('epoch' => 1.5), sealed('vault_id' => 'bad'), sealed('x' => 1), sealed.merge('attestation' => 'x' * 8193)]
    invalid.each { |item| expect { verifier.verify(item) }.to raise_error(errors::ValidationError) }
  end

  it 'requires a recent unexpired signature over the exact bytes' do
    expect { verifier.verify(sealed('exp' => 1.second.ago.to_i)) }.to raise_error(errors::ValidationError)
    expect { verifier.verify(sealed('exp' => 10.minutes.from_now.to_i)) }.to raise_error(errors::ForbiddenError)
    expect { verifier.verify(sealed('iat' => 30.seconds.from_now.to_i)) }.to raise_error(errors::ForbiddenError)
    expect { verifier.verify(sealed.merge('ciphertext' => Base64.strict_encode64('x' * 50))) }.to raise_error(errors::ForbiddenError)
  end

  it 'refuses private keys and missing configuration' do
    [rsa.to_pem, nil, ''].each do |key|
      with_modified_env('CHARTWEBPREM_R08_SIGNING_PUBLIC_KEY' => key) do
        expect { verifier.verify(sealed) }.to raise_error(errors::CircuitOpenError)
      end
    end
  end
end
